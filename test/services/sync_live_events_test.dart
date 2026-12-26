import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/sync/sync_live_events.dart';

void main() {
  group('parseSseStream', () {
    test('reads events, data and skips pings', () async {
      const raw =
          ': ping\n\n'
          'event: sync\ndata: {"seq":7}\n\n'
          ':ping\n\n'
          'event: revoked\ndata: {"device_id":"d"}\n\n'
          'data: line one\ndata: line two\n\n';
      final events = await parseSseStream(
        Stream.fromIterable([utf8.encode(raw)]),
      ).toList();
      expect(events, [
        (event: 'sync', data: '{"seq":7}'),
        (event: 'revoked', data: '{"device_id":"d"}'),
        (event: 'message', data: 'line one\nline two'),
      ]);
    });

    test('an event split across chunks still parses', () async {
      final events = await parseSseStream(
        Stream.fromIterable([
          utf8.encode('event: sy'),
          utf8.encode('nc\r\ndata: {"seq"'),
          utf8.encode(':12}\r\n\r\n'),
        ]),
      ).toList();
      expect(events, [(event: 'sync', data: '{"seq":12}')]);
    });
  });

  test('backoff grows, is jittered and capped', () {
    final live = SyncLiveEvents(
      open: () => throw UnimplementedError(),
      onEvent: (_) {},
      onReconnected: () {},
      random: Random(1),
    );
    for (var i = 0; i < 20; i++) {
      final d = live.backoffFor(i);
      final base = Duration(seconds: 2) * pow(2, min(i, 10)).toInt();
      final cap = base > const Duration(minutes: 2)
          ? const Duration(minutes: 2)
          : base;
      expect(d <= cap, isTrue);
      expect(d >= cap ~/ 2, isTrue);
    }
  });

  test('delivers events, reconnects after the server ends the stream, '
      'and stops cleanly', () async {
    var connections = 0;
    final open = <StreamController<List<int>>>[];
    final events = <SyncLiveEvent>[];
    var reconnected = 0;
    final gotRevoked = Completer<void>();
    final live = SyncLiveEvents(
      open: () async {
        connections++;
        final body = StreamController<List<int>>();
        open.add(body);
        if (connections == 1) {
          // One event, then the server ends the stream (as it does for a
          // lagging client).
          body.add(utf8.encode('event: sync\ndata: {"seq":3}\n\n'));
          Timer(const Duration(milliseconds: 30), body.close);
        } else {
          body.add(utf8.encode(': ping\n\nevent: revoked\ndata: {}\n\n'));
        }
        return SyncEventsConnection(
          statusCode: 200,
          body: body.stream,
          close: () => unawaited(body.close()),
        );
      },
      onEvent: (e) {
        events.add(e);
        if (e is SyncLiveRevoked && !gotRevoked.isCompleted) {
          gotRevoked.complete();
        }
      },
      onReconnected: () => reconnected++,
      initialBackoff: const Duration(milliseconds: 20),
    );

    live.start();
    await gotRevoked.future.timeout(const Duration(seconds: 5));
    expect(events.first, isA<SyncLiveChanged>());
    expect((events.first as SyncLiveChanged).seq, 3);
    expect(connections, 2);
    expect(reconnected, 1, reason: 'the caller syncs after a reconnect');
    expect(live.isConnected, isTrue);

    live.stop();
    expect(live.isConnected, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(open.last.isClosed, isTrue, reason: 'stop drops the connection');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(connections, 2, reason: 'no reconnect after stop');
  });

  test('a silent connection is treated as dead', () async {
    var connections = 0;
    final live = SyncLiveEvents(
      open: () async {
        connections++;
        return SyncEventsConnection(
          statusCode: 200,
          body: StreamController<List<int>>().stream, // never a byte
          close: () {},
        );
      },
      onEvent: (_) {},
      onReconnected: () {},
      initialBackoff: const Duration(milliseconds: 10),
      idleTimeout: const Duration(milliseconds: 50),
    );
    live.start();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    live.stop();
    expect(connections, greaterThan(1));
  });

  test('a rejected device wakes the sync once per attempt', () async {
    final events = <SyncLiveEvent>[];
    final live = SyncLiveEvents(
      open: () async => SyncEventsConnection(
        statusCode: 401,
        body: const Stream.empty(),
        close: () {},
      ),
      onEvent: events.add,
      onReconnected: () {},
      initialBackoff: const Duration(milliseconds: 500),
    );
    live.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    live.stop();
    expect(events, [isA<SyncLiveRevoked>()]);
  });

  test('a failing server is retried with backoff', () async {
    var attempts = 0;
    final live = SyncLiveEvents(
      open: () async {
        attempts++;
        throw const SocketException('refused');
      },
      onEvent: (_) {},
      onReconnected: () {},
      initialBackoff: const Duration(milliseconds: 10),
    );
    live.start();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    live.stop();
    final seen = attempts;
    expect(seen, greaterThan(2));
    expect(seen, lessThan(20), reason: 'backoff, not a busy loop');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(attempts, seen);
  });
}
