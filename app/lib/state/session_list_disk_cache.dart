import 'dart:convert';
import 'dart:io' show Platform;

import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';

/// Lightweight disk cache of recent remote [SessionSummary] rows so the
/// conversation drawer opens instantaneously on cold launch / reconnect
/// before the live `session/list` RPC completes.
abstract final class SessionListDiskCache {
  static const _keyPrefix = 'dsh_session_list_cache_v1_';
  static const _maxRows = 60;
  static const _maxJsonBytes = 128 * 1024;

  static String _keyFor(HostRef host) => '$_keyPrefix${host.kind.name}_${host.id}';

  static bool get _disabled => Platform.environment.containsKey('FLUTTER_TEST');

  static Future<List<SessionSummary>> load(HostRef host) async {
    if (_disabled || host.isLocal) return const [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyFor(host));
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <SessionSummary>[];
      for (final item in decoded) {
        if (item is Map<String, Object?>) {
          final summary = SessionSummary.fromJson(item);
          if (summary.sessionId.isNotEmpty) out.add(summary);
        } else if (item is Map) {
          final summary = SessionSummary.fromJson(Map<String, Object?>.from(item));
          if (summary.sessionId.isNotEmpty) out.add(summary);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static Future<void> save(HostRef host, List<SessionSummary> sessions) async {
    if (_disabled || host.isLocal) return;
    try {
      final sorted = List<SessionSummary>.of(sessions)
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final payload = <Map<String, Object?>>[];
      var approxBytes = 2;
      for (final s in sorted) {
        if (payload.length >= _maxRows) break;
        if (s.sessionId.isEmpty || s.raw.isEmpty) continue;
        // Cached rows are display-only until live sync arrives; mark not running.
        final row = Map<String, Object?>.of(s.raw)..['running'] = false;
        final encoded = jsonEncode(row);
        if (approxBytes + encoded.length + 1 > _maxJsonBytes) break;
        payload.add(row);
        approxBytes += encoded.length + 1;
      }
      final prefs = await SharedPreferences.getInstance();
      if (payload.isEmpty) {
        await prefs.remove(_keyFor(host));
      } else {
        await prefs.setString(_keyFor(host), jsonEncode(payload));
      }
    } catch (_) {
      // Best-effort cache; never block live session loading.
    }
  }
}
