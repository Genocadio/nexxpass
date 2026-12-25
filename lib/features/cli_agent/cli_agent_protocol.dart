import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The `nxp` command's wire format, version 1 (`docs/cli-env.md`).
///
/// Each message is one JSON object, framed by the native socket with a
/// 4-byte big-endian length. Requests carry `"v": 1` and an `"op"`; replies
/// carry `"ok"` and either the result or `"error"` (a stable code) with a
/// human `"message"`.
abstract final class CliProtocol {
  static const int version = 1;

  /// Longest command line shown in a prompt.
  static const int maxShownCommand = 120;

  static Uint8List ok(Map<String, Object?> result) =>
      encode({'ok': true, 'v': version, ...result});

  static Uint8List error(String code, String message) =>
      encode({'ok': false, 'v': version, 'error': code, 'message': message});

  static Uint8List encode(Map<String, Object?> json) =>
      Uint8List.fromList(utf8.encode(jsonEncode(json)));

  /// The request, or null when it is not a JSON object.
  static Map<String, Object?>? decode(Uint8List bytes) {
    try {
      final value = jsonDecode(utf8.decode(bytes));
      return value is Map<String, Object?> ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// Text a client sent, made safe to show in a prompt: one line, no
  /// control characters, bounded length.
  static String shown(String text, {int max = maxShownCommand}) {
    final clean = text
        .replaceAll(
          RegExp(r'[\x00-\x1F\x7F\u2028\u2029\u202A-\u202E\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r' +'), ' ')
        .trim();
    return clean.length > max ? '${clean.substring(0, max)}…' : clean;
  }
}
