/// Reading a file the Session's filesystem can see (deliverables, generated
/// images), wherever the Host runs.
///
/// * `workspaceFiles/stat` (JSON) names the file and its size on every
///   carrier.
/// * Bytes: `workspaceFiles/readBytes` byte windows on every carrier (over
///   HTTP the result is multipart, see binary_response.dart; the remote
///   tunnel delivers it as base64). Should a Host's HTTP answer not decode,
///   the HTTP carrier falls back to the authenticated
///   `GET /api/file?path=<absolute>` route (whole file, capped by the Host's
///   image byte limit, 20 MiB by default).
/// * `officeToPdf/render`: the official Web client's Office preview (the Host
///   converts DOC/DOCX/XLS/XLSX/PPT/PPTX with LibreOffice).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'carrier.dart';
import 'errors.dart';
import 'json.dart';
import 'session_api.dart';

/// One regular file as the Host sees it (`workspaceFiles/stat`).
class DshFileStat {
  const DshFileStat({required this.absolutePath, required this.version, this.bytes});

  factory DshFileStat.fromJson(Object? json) {
    final map = asMapOrEmpty(json);
    return DshFileStat(
      absolutePath: asString(map['absolutePath']) ?? '',
      version: asString(map['version']) ?? '',
      bytes: asInt(map['bytes']),
    );
  }

  /// Symlinks resolved, in the Host's execution world.
  final String absolutePath;

  /// Opaque freshness token.
  final String version;

  /// Size, when the backend reports it.
  final int? bytes;
}

/// Byte window size for paged reads over direct LAN links (the Host caps one window at 2 MiB).
const int fileWindowBytes = 2 * 1024 * 1024;

/// Gentle byte window size for paged reads over remote Relay/WebRTC tunnels so
/// large file frames never starve control heartbeats (head-of-line blocking).
const int relayFileWindowBytes = 256 * 1024;

const Duration _deniedPathCacheTtl = Duration(seconds: 60);
const int _deniedPathCacheMaxEntries = 256;

final class _DeniedPathEntry {
  const _DeniedPathEntry(this.error, this.expiresAt);
  final DshRemoteException error;
  final DateTime expiresAt;
}

final Expando<LinkedHashMap<String, _DeniedPathEntry>> _deniedPathCache =
    Expando<LinkedHashMap<String, _DeniedPathEntry>>('dshDeniedPathCache');

final Expando<Map<String, Future<DshFileStat>>> _inflightStatCalls =
    Expando<Map<String, Future<DshFileStat>>>('dshInflightStatCalls');

/// Returns true when the Host refused a workspace path as outside-root / denied.
bool isWorkspacePathDeniedError(DshRemoteException error) {
  final code = error.code;
  if (code == 'WORKSPACE_PATH_DENIED' ||
      code == 'workspace-file/not-allowed' ||
      code == 'workspace-file/outside-root') {
    return true;
  }
  final reason = asString(error.details['reason']);
  if (reason == 'outside-root') return true;
  final msg = error.message.toLowerCase();
  return msg.contains('outside-root') || msg.contains('outside root') || msg.contains('workspace_path_denied');
}

/// Throws the cached [DshRemoteException] if `(sessionId, path)` was recently
/// refused with `WORKSPACE_PATH_DENIED` / `outside-root` on this client.
void checkDeniedWorkspacePath(DshClient client, String sessionId, String path) {
  final map = _deniedPathCache[client];
  if (map == null || map.isEmpty) return;
  final key = '$sessionId\x00$path';
  final entry = map[key];
  if (entry == null) return;
  if (DateTime.now().isBefore(entry.expiresAt)) {
    throw entry.error;
  }
  map.remove(key);
}

/// Caches a non-retryable workspace path denial on [client] for 60 seconds so
/// repeated list/chat refreshes do not flood the relay tunnel with doomed RPCs.
void rememberDeniedWorkspacePath(DshClient client, String sessionId, String path, DshRemoteException error) {
  if (!isWorkspacePathDeniedError(error)) return;
  final map = _deniedPathCache[client] ??= LinkedHashMap<String, _DeniedPathEntry>();
  final key = '$sessionId\x00$path';
  map.remove(key);
  map[key] = _DeniedPathEntry(error, DateTime.now().add(_deniedPathCacheTtl));
  while (map.length > _deniedPathCacheMaxEntries) {
    map.remove(map.keys.first);
  }
}

extension DshFilesApi on DshClient {
  /// `workspaceFiles/stat`: [path] absolute or relative to the Session's
  /// working directory; files outside the workspace are allowed.
  ///
  /// Deduplicates concurrent in-flight calls for the same `(sessionId, path)`
  /// and negatively caches `outside-root` / `WORKSPACE_PATH_DENIED` errors
  /// for 60s to prevent flooding the remote tunnel.
  Future<DshFileStat> statFile(String sessionId, String path) {
    checkDeniedWorkspacePath(this, sessionId, path);
    final inflight = _inflightStatCalls[this] ??= <String, Future<DshFileStat>>{};
    final key = '$sessionId\x00$path';
    final existing = inflight[key];
    if (existing != null) return existing;

    late final Future<DshFileStat> future;
    future = () async {
      try {
        final value = await rpc.call('workspaceFiles/stat', {'workspaceFileScopeId': sessionId, 'path': path});
        return DshFileStat.fromJson(value);
      } on DshRemoteException catch (error) {
        rememberDeniedWorkspacePath(this, sessionId, path, error);
        rethrow;
      } finally {
        if (identical(inflight[key], future)) {
          unawaited(inflight.remove(key));
        }
      }
    }();
    inflight[key] = future;
    return future;
  }

  /// Whether [url] is served by this client's own engine, over HTTP.
  bool isEngineUrl(String url) {
    final carrier = this.carrier;
    return carrier is DshHttpCarrier && carrier.connection.ownUri(url) != null;
  }

  /// The bytes at [url], which [isEngineUrl] accepted, read with the session's
  /// credentials: no redirects, at most [maxBytes].
  Future<Uint8List> readEngineUrl(String url, {required int maxBytes}) async {
    final carrier = this.carrier;
    if (carrier is! DshHttpCarrier) throw ArgumentError.value(url, 'url', 'not this engine');
    final response = await carrier.connection.getBoundedOwn(url, maxBytes: maxBytes, autoUncompress: true);
    if (response.statusCode == 200) return response.body;
    throw DshHttpException(response.statusCode, 'GET ${Uri.parse(url).path}: HTTP ${response.statusCode}');
  }

  /// Whether this client can read raw file bytes at all.
  bool get canReadFileBytes => carrier is DshHttpCarrier || supportsEndpoint('workspaceFiles/readBytes');

  /// Streams a file's bytes to [onChunk], in order; returns the byte count.
  /// Each chunk is consumed before reporting progress or requesting the next
  /// window. An asynchronous [onChunk] is awaited; its failure stops the read.
  ///
  /// [maxBytes] refuses larger files up front (`workspace-file/too-large`)
  /// when the size is known. [onProgress] gets (received, total?).
  /// Failures are [DshRemoteException]s with `workspace-file/*` codes
  /// (`not-found`, `not-allowed`, `too-large`, `unsupported`), or the
  /// carrier's transport errors. A changed non-empty window version fails locally
  /// with `workspace-file/changed` before delivering that window. Missing versions
  /// remain compatible; this check does not provide an atomic file snapshot.
  Future<int> readFile(
    String sessionId,
    String path, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(int received, int? total)? onProgress,
    int? maxBytes,
    int prefetch = 1,
    int startOffset = 0,
    int? windowBytes,
  }) async {
    final stat = await statFile(sessionId, path);
    final total = stat.bytes;
    if (maxBytes != null && total != null && total > maxBytes) {
      throw DshRemoteException('workspace-file/too-large', '"$path" is $total bytes (limit $maxBytes)', {
        'path': path,
        'limit': maxBytes,
      });
    }
    final resumeOffset = startOffset > 0 ? startOffset : 0;
    final defaultWindow = carrier is DshHttpCarrier ? fileWindowBytes : relayFileWindowBytes;
    final effectiveWindow = (windowBytes ?? defaultWindow).clamp(64 * 1024, fileWindowBytes);
    onProgress?.call(resumeOffset, total);
    if (total != null && resumeOffset >= total) {
      return resumeOffset;
    }
    if (!supportsEndpoint('workspaceFiles/readBytes')) {
      throw DshRemoteException('workspace-file/unsupported', 'this connection cannot read file bytes', {'path': path});
    }
    var delivered = resumeOffset;
    Future<void> sink(Uint8List chunk) async {
      delivered += chunk.length;
      await onChunk(chunk);
    }

    // Fast path for LAN / direct HTTP connections on medium-large files (2~24 MiB):
    // download raw binary via `GET /api/file` directly, avoiding Base64 RPC overhead.
    // Files > 24 MiB stay on streaming windows so memory stays bounded and progress
    // updates smoothly without OOM risk.
    const maxWholeHttpBytes = 24 * 1024 * 1024;
    final directCarrier = carrier;
    if (resumeOffset == 0 &&
        directCarrier is DshHttpCarrier &&
        total != null &&
        total > fileWindowBytes &&
        total <= maxWholeHttpBytes &&
        stat.absolutePath.isNotEmpty) {
      try {
        final bytes = await _readWhole(directCarrier, stat.absolutePath, path, maxBytes);
        await onChunk(bytes);
        onProgress?.call(bytes.length, total);
        return bytes.length;
      } catch (_) {
        // Fall through to paged RPC readBytes below.
      }
    }

    try {
      return await _readWindows(
        sessionId,
        path,
        sink,
        onProgress,
        maxBytes,
        total,
        stat.version.isEmpty ? null : stat.version,
        prefetch: prefetch,
        startOffset: resumeOffset,
        windowBytes: effectiveWindow,
      );
    } on DshProtocolException {
      // An HTTP answer this client cannot decode: the plain file route, if
      // nothing has been handed out yet.
      final carrier = this.carrier;
      if (carrier is! DshHttpCarrier || delivered > 0) rethrow;
      final bytes = await _readWhole(carrier, stat.absolutePath.isEmpty ? path : stat.absolutePath, path, maxBytes);
      await onChunk(bytes);
      onProgress?.call(bytes.length, total ?? bytes.length);
      return bytes.length;
    }
  }

  /// `GET /api/file?path=<absolute>` (HTTP carrier only).
  Future<Uint8List> _readWhole(DshHttpCarrier carrier, String absolute, String path, int? maxBytes) async {
    final response = maxBytes == null
        ? await carrier.connection.get('/api/file', query: {'path': absolute}, timeout: const Duration(minutes: 5))
        : await carrier.connection.getBounded(
            '/api/file',
            query: {'path': absolute},
            maxBytes: maxBytes,
            timeout: const Duration(minutes: 5),
          );
    if (response.statusCode == 200) return response.body;
    throw DshRemoteException(
      switch (response.statusCode) {
        404 => 'workspace-file/not-found',
        403 => 'workspace-file/not-allowed',
        413 => 'workspace-file/too-large',
        _ => 'workspace-file/http-${response.statusCode}',
      },
      '/api/file: HTTP ${response.statusCode} ${response.text}'.trim(),
      {'path': path},
    );
  }

  Future<int> _readWindows(
    String sessionId,
    String path,
    FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(int received, int? total)? onProgress,
    int? maxBytes,
    int? total,
    String? expectedVersion, {
    int prefetch = 1,
    int startOffset = 0,
    int windowBytes = fileWindowBytes,
  }) async {
    final maxInFlight = prefetch.clamp(1, 6);
    if (maxInFlight <= 1 || total == null || (total - startOffset) <= windowBytes) {
      return _readWindowsSerial(
        sessionId,
        path,
        onChunk,
        onProgress,
        maxBytes,
        total,
        expectedVersion,
        startOffset: startOffset,
        windowBytes: windowBytes,
      );
    }

    Future<Map<String, Object?>> requestWindow(int offset, int length) => rpc
        .call('workspaceFiles/readBytes', {
          'workspaceFileScopeId': sessionId,
          'path': path,
          'options': {
            'range': {'offset': offset, 'length': length},
          },
        })
        .then(asMapOrEmpty);

    final pending = Queue<({int requestedLength, Future<Map<String, Object?>> future})>();
    void drainPending() {
      while (pending.isNotEmpty) {
        final entry = pending.removeFirst();
        unawaited(entry.future.then<void>((_) {}, onError: (_, _) {}));
      }
    }

    var nextRequestOffset = startOffset;
    final requestCap = maxBytes == null ? total : math.min(total, maxBytes);
    void enqueueUpToLimit() {
      while (pending.length < maxInFlight && nextRequestOffset < requestCap) {
        final length = math.min(windowBytes, requestCap - nextRequestOffset);
        final future = requestWindow(nextRequestOffset, length);
        pending.addLast((requestedLength: length, future: future));
        nextRequestOffset += length;
      }
    }

    var offset = startOffset;
    var versionRef = expectedVersion;
    try {
      enqueueUpToLimit();
      while (pending.isNotEmpty) {
        final current = pending.removeFirst();
        final value = await current.future;
        final version = asString(value['version']);
        if (version != null && version.isNotEmpty) {
          if (versionRef != null && version != versionRef) {
            throw DshRemoteException('workspace-file/changed', '"$path" changed while reading', {'path': path});
          }
          versionRef ??= version;
        }
        final raw = value['data'];
        final data = raw is String && raw.length > 256 * 1024 ? await _decodeLargeFileWindow(raw) : _bytesOf(raw);
        final nextOffset = offset + data.length;
        if (maxBytes != null && nextOffset > maxBytes) {
          throw DshRemoteException('workspace-file/too-large', '"$path" exceeds $maxBytes bytes', {
            'path': path,
            'limit': maxBytes,
          });
        }
        if (data.isNotEmpty) await onChunk(data);
        offset = nextOffset;
        onProgress?.call(offset, asInt(value['bytes']) ?? total);
        if (value['eof'] == true || data.isEmpty) {
          return offset;
        }
        // If a Host caps responses below windowBytes, pre-queued offsets
        // would skip bytes; discard them cleanly and finish serially.
        if (data.length < current.requestedLength) {
          drainPending();
          return await _readWindowsSerial(
            sessionId,
            path,
            onChunk,
            onProgress,
            maxBytes,
            total,
            versionRef,
            startOffset: offset,
            windowBytes: windowBytes,
          );
        }
        enqueueUpToLimit();
      }
      // File grew beyond initial stat.bytes without setting eof; continue serially.
      return await _readWindowsSerial(
        sessionId,
        path,
        onChunk,
        onProgress,
        maxBytes,
        total,
        versionRef,
        startOffset: offset,
        windowBytes: windowBytes,
      );
    } finally {
      drainPending();
    }
  }

  Future<int> _readWindowsSerial(
    String sessionId,
    String path,
    FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(int received, int? total)? onProgress,
    int? maxBytes,
    int? total,
    String? expectedVersion, {
    required int startOffset,
    int windowBytes = fileWindowBytes,
  }) async {
    var offset = startOffset;
    while (true) {
      final value = asMapOrEmpty(
        await rpc.call('workspaceFiles/readBytes', {
          'workspaceFileScopeId': sessionId,
          'path': path,
          'options': {
            'range': {'offset': offset, 'length': windowBytes},
          },
        }),
      );
      final version = asString(value['version']);
      if (version != null && version.isNotEmpty) {
        if (expectedVersion != null && version != expectedVersion) {
          throw DshRemoteException('workspace-file/changed', '"$path" changed while reading', {'path': path});
        }
        expectedVersion ??= version;
      }
      final raw = value['data'];
      final data = raw is String && raw.length > 256 * 1024 ? await _decodeLargeFileWindow(raw) : _bytesOf(raw);
      offset += data.length;
      if (maxBytes != null && offset > maxBytes) {
        throw DshRemoteException('workspace-file/too-large', '"$path" exceeds $maxBytes bytes', {
          'path': path,
          'limit': maxBytes,
        });
      }
      if (data.isNotEmpty) await onChunk(data);
      onProgress?.call(offset, asInt(value['bytes']) ?? total);
      if (value['eof'] == true || data.isEmpty) return offset;
    }
  }

  /// `officeToPdf/render`: the Host converts an Office file
  /// (DOC/DOCX/XLS/XLSX/PPT/PPTX) to PDF for a foreground preview; returns
  /// the PDF and the fonts the document wanted but the Host lacks.
  Future<({Uint8List pdf, List<String> missingFonts})> renderOfficePdf(String sessionId, String path) async {
    if (!supportsEndpoint('officeToPdf/render')) {
      throw DshRemoteException('workspace-file/unsupported', 'this connection cannot convert Office files', {
        'path': path,
      });
    }
    final value = asMapOrEmpty(
      await rpc.call('officeToPdf/render', {
        'workspaceFileScopeId': sessionId,
        'path': path,
        'priority': 'foreground',
      }, const Duration(minutes: 3)),
    );
    return (
      pdf: _bytesOf(value['data']),
      missingFonts: [for (final font in asListOrEmpty(value['missingFonts'])) ?asString(font)],
    );
  }

  /// The whole file in memory (small files: thumbnails, previews).
  Future<Uint8List> readFileBytes(String sessionId, String path, {int? maxBytes}) async {
    final builder = BytesBuilder(copy: false);
    await readFile(sessionId, path, onChunk: builder.add, maxBytes: maxBytes);
    return builder.takeBytes();
  }
}

/// Binary `data`: bytes over HTTP (multipart), base64 over the remote
/// tunnel, a JSON byte array from a test double.
Uint8List _bytesOf(Object? data) {
  if (data is Uint8List) return data;
  if (data is String) return base64Decode(data);
  if (data is List) return Uint8List.fromList([for (final b in data) asInt(b) ?? 0]);
  return Uint8List(0);
}

Future<Uint8List> _decodeLargeFileWindow(String data) => Isolate.run(() => base64Decode(data));
