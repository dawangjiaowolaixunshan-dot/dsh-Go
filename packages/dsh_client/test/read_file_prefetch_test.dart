import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

class _PrefetchCarrier extends DshCarrier {
  _PrefetchCarrier(
    this.payload, {
    this.capWindowBytes,
    this.changeVersionAtOffset,
    this.delayByOffset,
    this.failAtOffset,
  });

  final Uint8List payload;
  final int? capWindowBytes;
  final int? changeVersionAtOffset;
  final Duration Function(int offset)? delayByOffset;
  final int? failAtOffset;

  int inFlight = 0;
  int maxObservedInFlight = 0;
  final requestedOffsets = <int>[];

  @override
  String get kind => 'memory';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    if (endpoint == 'workspaceFiles/stat') {
      return RpcOk({
        'absolutePath': '/w/large.apk',
        'bytes': payload.length,
        'version': 'v1',
      });
    }
    if (endpoint == 'workspaceFiles/readBytes') {
      final range = ((args['options'] as Map)['range'] as Map);
      final offset = range['offset'] as int;
      final requested = range['length'] as int;
      requestedOffsets.add(offset);
      inFlight++;
      if (inFlight > maxObservedInFlight) maxObservedInFlight = inFlight;
      try {
        final delay = delayByOffset?.call(offset);
        if (delay != null) await Future<void>.delayed(delay);
        if (failAtOffset != null && offset == failAtOffset) {
          throw const DshProtocolException('simulated window failure');
        }
        final cap = capWindowBytes == null ? requested : math.min(requested, capWindowBytes!);
        final end = math.min(payload.length, offset + cap);
        final slice = offset >= payload.length ? Uint8List(0) : Uint8List.sublistView(payload, offset, end);
        final version = (changeVersionAtOffset != null && offset >= changeVersionAtOffset!) ? 'v2' : 'v1';
        return RpcOk({
          'data': slice,
          'eof': end >= payload.length,
          'bytes': payload.length,
          'version': version,
        });
      } finally {
        inFlight--;
      }
    }
    throw StateError('Unexpected endpoint: $endpoint');
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw UnsupportedError('unused');

  @override
  Future<void> close() async {}
}

Uint8List _patternedBytes(int length) {
  final data = Uint8List(length);
  for (var i = 0; i < length; i++) {
    data[i] = (i * 31 + (i >> 10)) & 0xff;
  }
  return data;
}

void main() {
  test('prefetch pipelines up to N windows in flight and preserves exact byte order despite out-of-order replies', () async {
    // 5 full windows + 12345 trailing bytes.
    final payload = _patternedBytes(fileWindowBytes * 5 + 12345);
    final carrier = _PrefetchCarrier(
      payload,
      // Make earlier chunks slower than later chunks so replies arrive out of order.
      delayByOffset: (offset) {
        final index = offset ~/ fileWindowBytes;
        return Duration(milliseconds: (6 - index) * 8);
      },
    );
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final out = BytesBuilder(copy: false);
    final progress = <int>[];
    final total = await client.readFile(
      's',
      'large.apk',
      prefetch: 4,
      onChunk: out.add,
      onProgress: (received, _) => progress.add(received),
    );

    expect(total, payload.length);
    expect(out.takeBytes(), payload);
    expect(carrier.maxObservedInFlight, 4);
    expect(progress.first, 0);
    expect(progress.last, payload.length);
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i], greaterThan(progress[i - 1]));
    }
  });

  test('short host window falls back cleanly to serial reads without skipping bytes', () async {
    final payload = _patternedBytes(fileWindowBytes * 2 + 50000);
    final carrier = _PrefetchCarrier(
      payload,
      capWindowBytes: 512 * 1024,
      delayByOffset: (_) => const Duration(milliseconds: 5),
    );
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final out = BytesBuilder(copy: false);
    final total = await client.readFile(
      's',
      'large.apk',
      prefetch: 4,
      onChunk: out.add,
    );

    expect(total, payload.length);
    expect(out.takeBytes(), payload);
  });

  test('version change mid-prefetch fails cleanly with zero leaked zone errors', () async {
    final payload = _patternedBytes(fileWindowBytes * 4);
    final carrier = _PrefetchCarrier(
      payload,
      changeVersionAtOffset: fileWindowBytes,
      failAtOffset: fileWindowBytes * 2,
      delayByOffset: (offset) => Duration(milliseconds: offset == 0 ? 5 : 20),
    );
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final zoneErrors = <Object>[];
    Object? caught;
    await runZonedGuarded(
      () async {
        try {
          await client.readFile('s', 'large.apk', prefetch: 4, onChunk: (_) {});
        } catch (error) {
          caught = error;
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      },
      (error, _) => zoneErrors.add(error),
    );

    expect(
      caught,
      isA<DshRemoteException>().having((e) => e.code, 'code', 'workspace-file/changed'),
    );
    expect(zoneErrors, isEmpty);
  });

  test('async consumer failure drains pending prefetched windows without leaked zone errors', () async {
    final payload = _patternedBytes(fileWindowBytes * 4);
    final carrier = _PrefetchCarrier(
      payload,
      failAtOffset: fileWindowBytes * 2,
      delayByOffset: (offset) => Duration(milliseconds: offset == 0 ? 5 : 25),
    );
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final failure = StateError('disk full');
    final zoneErrors = <Object>[];
    Object? caught;
    await runZonedGuarded(
      () async {
        try {
          await client.readFile(
            's',
            'large.apk',
            prefetch: 4,
            onChunk: (_) async {
              await Future<void>.delayed(const Duration(milliseconds: 5));
              throw failure;
            },
          );
        } catch (error) {
          caught = error;
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      },
      (error, _) => zoneErrors.add(error),
    );

    expect(caught, same(failure));
    expect(zoneErrors, isEmpty);
  });

  test('resumable startOffset with relay 512 KiB window and 2-way prefetch continues cleanly', () async {
    final totalBytes = relayFileWindowBytes * 5 + 4321;
    final resumeFrom = relayFileWindowBytes * 2;
    final payload = _patternedBytes(totalBytes);
    final carrier = _PrefetchCarrier(
      payload,
      delayByOffset: (_) => const Duration(milliseconds: 5),
    );
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final out = BytesBuilder(copy: false);
    final progressPoints = <int>[];
    final finalOffset = await client.readFile(
      's',
      'resume.apk',
      prefetch: 2,
      startOffset: resumeFrom,
      windowBytes: relayFileWindowBytes,
      onChunk: (chunk) => out.add(chunk),
      onProgress: (got, _) => progressPoints.add(got),
    );

    expect(finalOffset, totalBytes);
    expect(carrier.maxObservedInFlight, lessThanOrEqualTo(2));
    expect(progressPoints.first, resumeFrom);
    expect(progressPoints.last, totalBytes);
    expect(out.takeBytes(), payload.sublist(resumeFrom));
  });
}
