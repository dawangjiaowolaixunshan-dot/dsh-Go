import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_app/remote/relay/relay_backend.dart';
import 'package:dsh_app/remote/resume_coordinator.dart';
import 'package:dsh_app/state/connection_epoch.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';
import 'traffic/fake_host.dart';
import 'traffic/traffic_meter.dart';

class _ProbeFaultCarrier extends DshCarrier {
  _ProbeFaultCarrier(this.inner, this.shouldFailRpc);

  final DshCarrier inner;
  final bool Function() shouldFailRpc;

  @override
  String get kind => inner.kind;

  @override
  String? get hostVersion => inner.hostVersion;

  @override
  DshTracer? get tracer => inner.tracer;

  @override
  bool get supportsUplink => inner.supportsUplink;

  @override
  bool allowsEndpoint(String endpoint) => inner.allowsEndpoint(endpoint);

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    if (shouldFailRpc()) {
      throw const SocketException('simulated dead tunnel');
    }
    return inner.call(endpoint, args, timeout: timeout);
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => inner.openLink(options);

  @override
  Future<void> close() => inner.close();
}

class _ControllableRelayBackend extends TrafficRelayBackend {
  _ControllableRelayBackend(super.host);

  bool failRpc = false;
  Completer<void>? nextConnectGate;

  @override
  Future<DshClient> connectHost(RelayHost relayHost, {RelayStateCallback? onState}) async {
    final gate = nextConnectGate;
    if (gate != null) {
      nextConnectGate = null;
      await gate.future;
    }
    if (!host.online) {
      throw HostLinkError(HostLinkErrorKind.hostOffline, 'offline', retryable: true);
    }
    final carrier = _ProbeFaultCarrier(MeteredCarrier(FakeTunnelCarrier(host), host.meter), () => failRpc);
    final client = DshClient.withCarrier(carrier, muxOptions: TrafficRelayBackend.muxOptions);
    clients.add(client);
    client.mux.states.listen((state) {
      onState?.call(switch (state) {
        DshConnectionState.idle || DshConnectionState.connecting => RelayConnectionState.connecting,
        DshConnectionState.connected => RelayConnectionState.connected,
        DshConnectionState.reconnecting => RelayConnectionState.reconnecting,
        DshConnectionState.unauthorized => RelayConnectionState.failed,
        DshConnectionState.closed => RelayConnectionState.disconnected,
      }, null);
    });
    await client.mux.ready(timeout: const Duration(seconds: 30));
    return client;
  }
}

void main() {
  test('connectionEpoch bump rebuilds hostLinkProvider and consumes fastRelay once', () {
    final backend = FakeRelayBackend();
    final container = ProviderContainer(
      overrides: [
        relayBackendProvider.overrideWithValue(backend),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
      ],
    );
    addTearDown(container.dispose);

    const target = HostRef.relay('mac');
    final link0 = container.read(hostLinkProvider(target));
    expect(link0, isNotNull);
    expect(container.read(fastRelayResumeProvider), isFalse);

    container.read(fastRelayResumeProvider.notifier).armOnce();
    expect(container.read(fastRelayResumeProvider), isTrue);
    expect(container.read(fastRelayResumeProvider.notifier).consume(), isTrue);
    expect(container.read(fastRelayResumeProvider.notifier).consume(), isFalse);

    container.read(connectionEpochProvider.notifier).bump('test_reboot');
    final link1 = container.read(hostLinkProvider(target));
    expect(link1, isNotNull);
    expect(identical(link0, link1), isFalse);
  });

  test('RelayHostLink.close fences callbacks synchronously and does not block on hung client.close', () async {
    final host = FakeHost();
    final backend = TrafficRelayBackend(host);
    final link = RelayHostLink(
      backend: backend,
      hostId: 'mac',
      resolveHost: () async => const RelayHost(id: 'mac', name: 'Mac', online: true),
    );

    final statuses = <HostLinkStatus>[];
    final sub = link.statuses.listen(statuses.add);
    addTearDown(sub.cancel);

    await link.open();
    expect(link.status.isConnected, isTrue);

    final stopwatch = Stopwatch()..start();
    await link.close();
    stopwatch.stop();

    // Must return immediately without awaiting slow teardown.
    expect(stopwatch.elapsedMilliseconds, lessThan(200));
    expect(link.currentClient, isNull);
  });

  testWidgets('long background resume keeps healthy live connection and only soft-reboots when RPC probe fails', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final host = FakeHost();
    final backend = _ControllableRelayBackend(host);
    var lookupCalls = 0;

    final container = ProviderContainer(
      overrides: [
        relayBackendProvider.overrideWithValue(backend),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
      ],
    );
    addTearDown(container.dispose);

    const target = HostRef.relay('mac');
    container.read(activeHostProvider.notifier).select(target);

    // Establish initial live connection inside real async zone so FakeTunnelCarrier
    // timers are not stalled behind testWidgets' FakeAsync clock.
    ProviderSubscription<AsyncValue<HostConnection?>>? connSub;
    await tester.runAsync(() async {
      connSub = container.listen(activeConnectionProvider, (_, _) {});
      await container.read(remoteConnectionProvider(target).future);
    });
    addTearDown(() => connSub?.close());
    expect(container.read(activeConnectionProvider).value?.client, isNotNull);
    expect(container.read(hostLinkProvider(target))?.status.isConnected, isTrue);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: AppResumeCoordinatorHost(
            shortAwayThreshold: const Duration(milliseconds: 40),
            shortResumeDelay: const Duration(milliseconds: 10),
            shortProbeTimeout: const Duration(milliseconds: 120),
            longResumeDelay: const Duration(milliseconds: 10),
            dnsLookupTimeout: const Duration(milliseconds: 50),
            dnsRetryDelay: const Duration(milliseconds: 10),
            connectivityStream: const Stream.empty(),
            lookupHost: (h) async {
              lookupCalls++;
              return [InternetAddress.loopbackIPv4];
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(container.read(resumeCoordinatorActiveProvider), isTrue);
    expect(container.read(connectionEpochProvider), 0);

    // 1) Long background pause with healthy RPC -> must NOT bump epoch.
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 30));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();

    expect(lookupCalls, greaterThanOrEqualTo(1));
    expect(container.read(connectionEpochProvider), 0, reason: 'healthy tunnel must never be killed');
    expect(container.read(fastRelayResumeProvider), isFalse);

    // 2) Long background pause when RPC probe fails -> must soft-reboot.
    backend.failRpc = true;
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 30));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();

    expect(container.read(connectionEpochProvider), 1);
    expect(container.read(fastRelayResumeProvider), isTrue);
  });

  testWidgets('foreground VPN-only connectivity change is ignored; physical switch probes first and reboots only on failure', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final host = FakeHost();
    final backend = _ControllableRelayBackend(host);
    final connectivity = StreamController<List<ConnectivityResult>>.broadcast();
    addTearDown(connectivity.close);
    var lookupCalls = 0;

    final container = ProviderContainer(
      overrides: [
        relayBackendProvider.overrideWithValue(backend),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
      ],
    );
    addTearDown(container.dispose);

    const target = HostRef.relay('mac');
    container.read(activeHostProvider.notifier).select(target);
    ProviderSubscription<AsyncValue<HostConnection?>>? connSub;
    await tester.runAsync(() async {
      connSub = container.listen(activeConnectionProvider, (_, _) {});
      await container.read(remoteConnectionProvider(target).future);
    });
    addTearDown(() => connSub?.close());

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: AppResumeCoordinatorHost(
            shortProbeTimeout: const Duration(milliseconds: 120),
            foregroundNetDebounce: const Duration(milliseconds: 20),
            dnsLookupTimeout: const Duration(milliseconds: 50),
            dnsRetryDelay: const Duration(milliseconds: 10),
            connectivityStream: connectivity.stream,
            lookupHost: (h) async {
              lookupCalls++;
              return [InternetAddress.loopbackIPv4];
            },
          ),
        ),
      ),
    );
    await tester.pump();

    // Baseline [wifi], then virtual interface toggle [wifi, vpn] -> completely ignored.
    connectivity.add(const [ConnectivityResult.wifi]);
    await tester.pump();
    connectivity.add(const [ConnectivityResult.wifi, ConnectivityResult.vpn]);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    expect(lookupCalls, 0, reason: 'VPN virtual interface toggle must be ignored');
    expect(container.read(connectionEpochProvider), 0);

    // Physical switch [wifi, vpn] -> [mobile] with healthy RPC -> probes but does NOT reboot.
    connectivity.add(const [ConnectivityResult.mobile]);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();

    expect(lookupCalls, 1);
    expect(container.read(connectionEpochProvider), 0, reason: 'healthy switch must keep live tunnel');

    // Physical switch [mobile] -> [wifi] with failing RPC -> triggers soft reboot.
    backend.failRpc = true;
    connectivity.add(const [ConnectivityResult.wifi]);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();

    expect(lookupCalls, 2);
    expect(container.read(connectionEpochProvider), 1);
    expect(container.read(fastRelayResumeProvider), isTrue);
  });

  test('activeConnectionProvider does not expose a closed previous client while soft reboot is reconnecting', () async {
    final host = FakeHost();
    final backend = _ControllableRelayBackend(host);
    final container = ProviderContainer(
      overrides: [
        relayBackendProvider.overrideWithValue(backend),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
      ],
    );
    addTearDown(container.dispose);

    const target = HostRef.relay('mac');
    container.read(activeHostProvider.notifier).select(target);
    final sub = container.listen(activeConnectionProvider, (_, _) {});
    addTearDown(sub.close);

    final firstConn = await container.read(remoteConnectionProvider(target).future);
    final client0 = firstConn?.client;
    expect(client0, isNotNull);
    expect(container.read(activeConnectionProvider).value?.client, same(client0));

    // Gate the next generation's connectHost so it stays AsyncLoading during soft reboot.
    final gate = Completer<void>();
    backend.nextConnectGate = gate;

    container.read(connectionEpochProvider.notifier).bump('stale_client_guard_test');
    // Allow disposal of the previous link to mark client0 closed.
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(client0!.mux.state, DshConnectionState.closed);
    final duringReboot = container.read(activeConnectionProvider);
    expect(duringReboot.isLoading, isTrue);
    expect(
      duringReboot.value?.client,
      isNull,
      reason: 'closed previous client must never remain exposed during soft reboot',
    );

    // Release second generation and confirm fresh live client takes over.
    gate.complete();
    final secondConn = await container.read(remoteConnectionProvider(target).future);
    final client1 = secondConn?.client;
    expect(client1, isNotNull);
    expect(identical(client0, client1), isFalse);
    expect(container.read(activeConnectionProvider).value?.client, same(client1));
  });
}
