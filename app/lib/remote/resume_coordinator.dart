import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/connection_epoch.dart';
import '../state/connection_state.dart';
import '../state/hosts_state.dart';
import '../state/sessions_state.dart';

/// Marks whether [AppResumeCoordinatorHost] is mounted and actively orchestrating
/// relay foreground/network recovery (suppressing raw 0ms `networkKicks` on
/// `RelayHostLink` so Android's unfreeze window never triggers a racing probe).
class ResumeCoordinatorActiveController extends Notifier<bool> {
  @override
  bool build() => false;

  void setActive(bool value) {
    if (state != value) state = value;
  }
}

final resumeCoordinatorActiveProvider = NotifierProvider<ResumeCoordinatorActiveController, bool>(
  ResumeCoordinatorActiveController.new,
);

/// Coordinates foreground resume and network-switch recovery for Relay hosts.
///
/// Mounted once in the app shell (next to `BackgroundNetHost`), draws nothing.
class AppResumeCoordinatorHost extends ConsumerStatefulWidget {
  const AppResumeCoordinatorHost({
    super.key,
    this.shortAwayThreshold = const Duration(seconds: 15),
    this.shortResumeDelay = const Duration(milliseconds: 250),
    this.shortProbeTimeout = const Duration(milliseconds: 1800),
    this.longResumeDelay = const Duration(milliseconds: 400),
    this.dnsLookupTimeout = const Duration(milliseconds: 1500),
    this.dnsRetryDelay = const Duration(milliseconds: 300),
    this.lookupHost,
    this.connectivityStream,
  });

  final Duration shortAwayThreshold;
  final Duration shortResumeDelay;
  final Duration shortProbeTimeout;
  final Duration longResumeDelay;
  final Duration dnsLookupTimeout;
  final Duration dnsRetryDelay;
  final Future<List<InternetAddress>> Function(String host)? lookupHost;
  final Stream<List<ConnectivityResult>>? connectivityStream;

  @override
  ConsumerState<AppResumeCoordinatorHost> createState() => _AppResumeCoordinatorHostState();
}

class _AppResumeCoordinatorHostState extends ConsumerState<AppResumeCoordinatorHost> {
  AppLifecycleListener? _lifecycle;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  List<ConnectivityResult>? _lastConnectivity;
  DateTime? _backgroundedAt;
  bool _networkChangedWhileAway = false;
  int _resumeSeq = 0;
  Timer? _foregroundNetDebounce;
  late final ResumeCoordinatorActiveController _activeController;

  @override
  void initState() {
    super.initState();
    _activeController = ref.read(resumeCoordinatorActiveProvider.notifier);
    Future.microtask(() {
      if (mounted) _activeController.setActive(true);
    });
    _lifecycle = AppLifecycleListener(
      onHide: _onLeaveForeground,
      onPause: _onLeaveForeground,
      onResume: _onResume,
    );
    try {
      final stream = widget.connectivityStream ?? Connectivity().onConnectivityChanged;
      _connectivitySub = stream.listen(_onConnectivityChanged, onError: (_) {});
    } catch (_) {
      // Tests or desktop platforms without Connectivity plugin.
    }
  }

  @override
  void dispose() {
    _resumeSeq++;
    _foregroundNetDebounce?.cancel();
    _lifecycle?.dispose();
    unawaited(_connectivitySub?.cancel());
    // Defer provider mutation out of dispose lifecycle if container is still alive.
    final notifier = _activeController;
    Future.microtask(() {
      try {
        notifier.setActive(false);
      } catch (_) {}
    });
    super.dispose();
  }

  void _onLeaveForeground() {
    _resumeSeq++;
    _foregroundNetDebounce?.cancel();
    _backgroundedAt ??= DateTime.now();
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final previous = _lastConnectivity;
    _lastConnectivity = results;
    if (previous == null) return;
    if (_sameInterfaces(previous, results)) return;
    if (_backgroundedAt != null) {
      _networkChangedWhileAway = true;
      return;
    }
    // Foreground network switch (e.g. Wi-Fi <-> 5G): debounce briefly then soft-reboot relay.
    if (results.contains(ConnectivityResult.none)) return;
    if (ref.read(activeHostProvider).kind != HostKind.relay) return;
    _foregroundNetDebounce?.cancel();
    final seq = ++_resumeSeq;
    _foregroundNetDebounce = Timer(widget.longResumeDelay, () {
      if (!mounted || seq != _resumeSeq) return;
      unawaited(_recoverWithGate(seq: seq, reason: 'foreground_network_switch'));
    });
  }

  static bool _sameInterfaces(List<ConnectivityResult> a, List<ConnectivityResult> b) {
    if (a.length != b.length) return false;
    final setA = a.toSet();
    final setB = b.toSet();
    return setA.length == setB.length && setA.containsAll(setB);
  }

  void _onResume() {
    final backgroundedAt = _backgroundedAt;
    final networkChanged = _networkChangedWhileAway;
    _backgroundedAt = null;
    _networkChangedWhileAway = false;
    _foregroundNetDebounce?.cancel();

    if (backgroundedAt == null) return;
    if (ref.read(activeHostProvider).kind != HostKind.relay) return;

    final awayDuration = DateTime.now().difference(backgroundedAt);
    final seq = ++_resumeSeq;
    if (!networkChanged && awayDuration < widget.shortAwayThreshold) {
      unawaited(_handleShortResume(seq: seq, awayDuration: awayDuration));
    } else {
      final reason = networkChanged ? 'resume_network_changed' : 'long_resume';
      unawaited(_handleLongResume(seq: seq, awayDuration: awayDuration, reason: reason));
    }
  }

  Future<void> _handleShortResume({required int seq, required Duration awayDuration}) async {
    debugPrint('[dsh-resume] short resume (${awayDuration.inMilliseconds}ms away), waiting ${widget.shortResumeDelay.inMilliseconds}ms');
    await Future<void>.delayed(widget.shortResumeDelay);
    if (!mounted || seq != _resumeSeq) return;
    if (ref.read(activeHostProvider).kind != HostKind.relay) return;

    final connAsync = ref.read(activeConnectionProvider);
    final client = connAsync.value?.client;
    final host = ref.read(activeHostProvider);
    final link = ref.read(hostLinkProvider(host));
    if (client == null || link == null || !link.status.isConnected) {
      debugPrint('[dsh-resume] short resume: link not connected, triggering fast soft reboot');
      hardResetConnectionStack(ref, reason: 'short_resume_not_connected', fastRelay: true);
      return;
    }

    try {
      // Real business RPC probe with hard timeout instead of trusting local socket flags.
      await client.listSessions().timeout(widget.shortProbeTimeout);
      if (!mounted || seq != _resumeSeq) return;
      debugPrint('[dsh-resume] short resume: RPC probe succeeded, refreshing sessions silently');
      unawaited(ref.read(sessionsProvider.notifier).refresh().catchError((_) {}));
    } catch (e) {
      if (!mounted || seq != _resumeSeq) return;
      debugPrint('[dsh-resume] short resume: RPC probe failed ($e), triggering fast soft reboot');
      hardResetConnectionStack(ref, reason: 'short_resume_rpc_dead', fastRelay: true);
    }
  }

  Future<void> _handleLongResume({
    required int seq,
    required Duration awayDuration,
    required String reason,
  }) async {
    debugPrint('[dsh-resume] $reason (${awayDuration.inSeconds}s away), waiting ${widget.longResumeDelay.inMilliseconds}ms');
    await Future<void>.delayed(widget.longResumeDelay);
    if (!mounted || seq != _resumeSeq) return;
    await _recoverWithGate(seq: seq, reason: reason);
  }

  Future<void> _recoverWithGate({required int seq, required String reason}) async {
    if (!mounted || seq != _resumeSeq) return;
    if (ref.read(activeHostProvider).kind != HostKind.relay) return;

    final relayHost = _resolveRelayHost();
    if (relayHost != null && relayHost.isNotEmpty) {
      await _waitForNetworkReady(relayHost, seq: seq);
    }
    if (!mounted || seq != _resumeSeq) return;
    if (ref.read(activeHostProvider).kind != HostKind.relay) return;

    hardResetConnectionStack(ref, reason: reason, fastRelay: true);
  }

  String? _resolveRelayHost() {
    try {
      final custom = ref.read(relayServerProvider);
      final uri = Uri.tryParse(custom ?? defaultRelayServer);
      if (uri != null && uri.host.isNotEmpty) return uri.host;
      final label = ref.read(relayBackendProvider).serverLabel;
      return label.isNotEmpty ? label : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _waitForNetworkReady(String host, {required int seq}) async {
    final lookup = widget.lookupHost ?? InternetAddress.lookup;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (!mounted || seq != _resumeSeq) return;
      try {
        final addresses = await lookup(host).timeout(widget.dnsLookupTimeout);
        if (addresses.isNotEmpty) {
          debugPrint('[dsh-resume] network gate passed for $host (attempt ${attempt + 1})');
          return;
        }
      } catch (e) {
        debugPrint('[dsh-resume] network gate attempt ${attempt + 1} failed for $host: $e');
      }
      if (attempt == 0) {
        await Future<void>.delayed(widget.dnsRetryDelay);
      }
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
