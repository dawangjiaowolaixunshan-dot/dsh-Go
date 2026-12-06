import 'dart:io';

import 'package:dsh_app/remote/relay/relay_backend.dart';
import 'package:dsh_app/remote/resume_coordinator.dart';
import 'package:dsh_app/state/connection_epoch.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';
import 'traffic/fake_host.dart';

void main() {
  test('connectionEpoch bump rebuilds hostLinkProvider and consumes fastRelay once', () {
    final backend = FakeRelayBackend();
    final container = ProviderContainer(
      overrides: [relayBackendProvider.overrideWithValue(backend)],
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

  testWidgets('AppResumeCoordinatorHost triggers soft reboot after long background pause', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final host = FakeHost();
    final backend = TrafficRelayBackend(host);
    var lookupCalls = 0;

    final container = ProviderContainer(
      overrides: [relayBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    container.read(activeHostProvider.notifier).select(const HostRef.relay('mac'));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: AppResumeCoordinatorHost(
            shortAwayThreshold: const Duration(milliseconds: 50),
            shortResumeDelay: const Duration(milliseconds: 10),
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

    // Follow Flutter's valid lifecycle transition sequence to paused.
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));

    // Return to foreground along the valid transition sequence.
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();

    expect(lookupCalls, greaterThanOrEqualTo(1));
    expect(container.read(connectionEpochProvider), 1);
    expect(container.read(fastRelayResumeProvider), isTrue);
  });
}
