import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// What the server's event stream said.
sealed class SyncLiveEvent {
  const SyncLiveEvent();
}

/// Another device committed changes; [seq] is the account's new high
/// watermark (null when the server did not say).
class SyncLiveChanged extends SyncLiveEvent {
  const SyncLiveChanged(this.seq);
  final int? seq;
}

/// This device was revoked. The next sync request gets the signed
/// `device_revoked` answer and runs the usual revocation handling, so the
/// event itself is only a wake-up.
class SyncLiveRevoked extends SyncLiveEvent {
  const SyncLiveRevoked();
}

/// An open event-stream response: its status, body bytes, and a way to drop
/// the connection.
class SyncEventsConnection {
  SyncEventsConnection({
    required this.statusCode,
    required this.body,
    required this.close,
  });

  /// Wraps a real HTTP response; closing destroys its socket.
  factory SyncEventsConnection.fromResponse(HttpClientResponse response) =>
      SyncEventsConnection(
        statusCode: response.statusCode,
        body: response,
        close: () => unawaited(
          response.detachSocket().then((s) => s.destroy()).catchError((_) {}),
        ),
      );

  final int statusCode;
  final Stream<List<int>> body;
  final void Function() close;
}

/// Opens the signed `GET /v1/sync/events` request, or throws. Supplied by
/// [SyncClient] so signing and URL checks stay there.
typedef SyncEventsOpener = Future<SyncEventsConnection> Function();

/// Parses a Server-Sent Events byte stream into (event, data) pairs.
///
/// Only what the NexxPass server sends is needed: `event:` and `data:` lines,
/// a blank line ending each event, and comment lines (`: ping`) ignored.
@visibleForTesting
Stream<({String event, String data})> parseSseStream(
  Stream<List<int>> bytes,
) async* {
  var event = 'message';
  final data = StringBuffer();
  var hasData = false;
  await for (final line
      in bytes.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.isEmpty) {
      if (hasData || event != 'message') {
        yield (event: event, data: data.toString());
      }
      event = 'message';
      data.clear();
      hasData = false;
      continue;
    }
    if (line.startsWith(':')) continue;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        event = value;
      case 'data':
        if (hasData) data.write('\n');
        data.write(value);
        hasData = true;
    }
  }
}

/// Keeps one live connection to the sync server's event stream while the
/// app is in the foreground and unlocked, so changes from other devices
/// arrive in seconds instead of at the next poll.
///
/// The stream carries no vault data: only "something changed, seq N" and
/// "you were revoked". Any event just wakes the regular, signed sync. When
/// the connection drops (network change, server restart, the server ending
/// a lagging stream) it reconnects with jittered exponential backoff, and
/// the caller syncs on reconnect so nothing sent meanwhile is missed.
class SyncLiveEvents {
  SyncLiveEvents({
    required this.open,
    required this.onEvent,
    required this.onReconnected,
    Random? random,
    this.initialBackoff = const Duration(seconds: 2),
    this.maxBackoff = const Duration(minutes: 2),
    this.idleTimeout = const Duration(seconds: 45),
  }) : _random = random ?? Random();

  final SyncEventsOpener open;
  final void Function(SyncLiveEvent event) onEvent;

  /// Called each time a connection is (re)established after the first: the
  /// caller syncs, since events sent while disconnected are not replayed.
  final void Function() onReconnected;

  final Duration initialBackoff;
  final Duration maxBackoff;

  /// The server pings every 15 s; no bytes for this long means a dead
  /// connection (a sleeping laptop, a NAT that dropped it) and we reconnect.
  final Duration idleTimeout;

  final Random _random;
  bool _running = false;
  bool _everConnected = false;
  int _failures = 0;
  Timer? _retryTimer;
  StreamSubscription<({String event, String data})>? _sub;
  SyncEventsConnection? _response;
  Timer? _idleTimer;
  int _generation = 0;

  bool get isRunning => _running;

  /// Whether a connection is open right now (for status and tests).
  bool get isConnected => _sub != null;

  void start() {
    if (_running) return;
    _running = true;
    _failures = 0;
    unawaited(_connect(_generation));
  }

  /// Closes the connection and stops reconnecting.
  void stop() {
    if (!_running) return;
    _running = false;
    _everConnected = false;
    _generation++;
    _retryTimer?.cancel();
    _retryTimer = null;
    _closeConnection();
  }

  void _closeConnection() {
    _idleTimer?.cancel();
    _idleTimer = null;
    final sub = _sub;
    _sub = null;
    unawaited(sub?.cancel());
    final response = _response;
    _response = null;
    response?.close();
  }

  Future<void> _connect(int generation) async {
    if (!_running || generation != _generation) return;
    final SyncEventsConnection response;
    try {
      response = await open();
    } catch (e) {
      debugPrint('[SyncLiveEvents] connect failed: $e');
      _scheduleRetry(generation);
      return;
    }
    if (!_running || generation != _generation) {
      response.close();
      return;
    }
    if (response.statusCode != 200) {
      debugPrint('[SyncLiveEvents] HTTP ${response.statusCode}');
      response.close();
      // A 401/403 is the device being rejected: the regular sync reports and
      // handles that, so wake it once and back off like any failure.
      if (response.statusCode == 401 || response.statusCode == 403) {
        onEvent(const SyncLiveRevoked());
      }
      _scheduleRetry(generation);
      return;
    }

    _response = response;
    _failures = 0;
    if (_everConnected) onReconnected();
    _everConnected = true;
    _resetIdle(generation);

    // Pings are comment lines, which the parser drops; watch raw bytes for
    // liveness instead.
    final liveBytes = response.body.map((chunk) {
      _resetIdle(generation);
      return chunk;
    });
    _sub = parseSseStream(liveBytes).listen(
      (e) {
        switch (e.event) {
          case 'sync':
            int? seq;
            try {
              final decoded = jsonDecode(e.data);
              if (decoded is Map && decoded['seq'] is num) {
                seq = (decoded['seq'] as num).toInt();
              }
            } catch (_) {}
            onEvent(SyncLiveChanged(seq));
          case 'revoked':
            onEvent(const SyncLiveRevoked());
        }
      },
      onError: (Object e) {
        debugPrint('[SyncLiveEvents] stream error: $e');
        _onClosed(generation);
      },
      onDone: () => _onClosed(generation),
      cancelOnError: true,
    );
  }

  void _resetIdle(int generation) {
    _idleTimer?.cancel();
    _idleTimer = Timer(idleTimeout, () {
      debugPrint('[SyncLiveEvents] no ping for $idleTimeout; reconnecting');
      _onClosed(generation);
    });
  }

  void _onClosed(int generation) {
    if (generation != _generation) return;
    _closeConnection();
    if (!_running) return;
    // A stream that ran fine and then ended (server restart, lag cut-off)
    // reconnects quickly; repeated failures back off.
    _scheduleRetry(generation);
  }

  void _scheduleRetry(int generation) {
    if (!_running || generation != _generation) return;
    _retryTimer?.cancel();
    final delay = backoffFor(_failures);
    _failures++;
    _retryTimer = Timer(delay, () => unawaited(_connect(generation)));
  }

  /// Exponential backoff with full jitter in [base/2, base], capped.
  @visibleForTesting
  Duration backoffFor(int failures) {
    final base = initialBackoff * pow(2, min(failures, 10)).toInt();
    final capped = base > maxBackoff ? maxBackoff : base;
    final ms = capped.inMilliseconds;
    return Duration(milliseconds: ms ~/ 2 + _random.nextInt(ms ~/ 2 + 1));
  }
}
