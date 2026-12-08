import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../remote/link_status.dart';
import '../state/chat_state.dart';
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
    this.shortProbeTimeout = const Duration(milliseconds: 2500),
    this.longResumeDelay = const Duration(milliseconds: 400),
    this.foregroundNetDebounce = const Duration(milliseconds: 800),
    this.connectingGraceTimeout = const Duration(milliseconds: 2000),
    this.dnsLookupTimeout = const Duration(milliseconds: 1500),
    this.dnsRetryDelay = const Duration(milliseconds: 300),
    this.lookupHost,
    this.connectivityStream,
  });

  final Duration shortAwayThreshold;
  final Duration shortResumeDelay;
  final Duration shortProbeTimeout;
  final Duration longResumeDelay;
  final Duration foregroundNetDebounce;
  final Duration connectingGraceTimeout;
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
      onPause: _onLeaveForeground,
      onResume: _onResume,
    );
    try {
      final stream = widget.connectivityStream ??
          (Platform.environment.containsKey('FLUTTER_TEST') ? null : Connectivity().onConnectivityChanged);
      _connectivitySub = stream?.listen(_onConnectivityChanged, onError: (_) {});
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
    final prevPhysical = _physicalInterfaces(previous);
    final currPhysical = _physicalInterfaces(results);
    final recoveredFromNone =
        (prevPhysical.isEmpty || previous.contains(ConnectivityResult.none)) &&
        currPhysical.isNotEmpty &&
        !results.contains(ConnectivityResult.none);
    if (_sameInterfaceSets(prevPhysical, currPhysical) && !recoveredFromNone) {
      return;
    }
    if (_backgroundedAt != null) {
      _networkChangedWhileAway = true;
      return;
    }
    if (currPhysical.isEmpty || results.contains(ConnectivityResult.none)) return;
    if (ref.read(activeHostProvider).kind != HostKind.relay) return;
    _foregroundNetDebounce?.cancel();
    final seq = ++_resumeSeq;
    _foregroundNetDebounce = Timer(widget.foregroundNetDebounce, () {
      if (!mounted || seq != _resumeSeq) return;
      unawaited(_recoverWithGate(seq: seq, reason: 'foreground_network_switch'));
    });
  }

  static Set<ConnectivityResult> _physicalInterfaces(List<ConnectivityResult> results) {
    return {
      for (final r in results)
        if (r == ConnectivityResult.wifi || r == ConnectivityResult.mobile || r == ConnectivityResult.ethernet) r,
    };
  }

  static bool _sameInterfaceSets(Set<ConnectivityResult> a, Set<ConnectivityResult> b) {
    return a.length == b.length && a.containsAll(b);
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
    debugPrint(
      '[dsh-resume] short resume (${awayDuration.inMilliseconds}ms away), waiting ${widget.shortResumeDelay.inMilliseconds}ms',
    );
    // Happy-Eyeballs style non-blocking DNS prewarm so a 600ms probe fallback
    // hits warm system DNS cache immediately on fast relay switchover.
    _prewarmRelayDns();
    await Future<void>.delayed(widget.shortResumeDelay);
    await _probeOrHardReset(seq: seq, reason: 'short_resume');
  }

  void _prewarmRelayDns() {
    final relayHost = _resolveRelayHost();
    if (relayHost == null || relayHost.isEmpty) return;
    final lookup = widget.lookupHost ?? InternetAddress.lookup;
    unawaited(lookup(relayHost).timeout(widget.dnsLookupTimeout).catchError((_) => const <InternetAddress>[]));
  }

  Future<void> _handleLongResume({
    required int seq,
    required Duration awayDuration,
    required String reason,
  }) async {
    debugPrint(
      '[dsh-resume] $reason (${awayDuration.inSeconds}s away), waiting ${widget.longResumeDelay.inMilliseconds}ms',
    );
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
    await _probeOrHardReset(seq: seq, reason: reason);
  }

  Future<void> _probeOrHardReset({required int seq, required String reason}) async {
    if (!mounted || seq != _resumeSeq) return;
    final host = ref.read(activeHostProvider);
    if (host.kind != HostKind.relay) return;

    final connAsync = ref.read(activeConnectionProvider);
    final client = connAsync.value?.client;
    final link = ref.read(hostLinkProvider(host));
    if (client == null ||
        link == null ||
        client.mux.state == DshConnectionState.closed ||
        link.status.phase == HostLinkPhase.failed) {
      debugPrint('[dsh-resume] $reason: link/client dead or missing, triggering fast soft reboot');
      hardResetConnectionStack(ref, reason: '${reason}_not_connected', fastRelay: true);
      return;
    }

    if (!link.status.isConnected) {
      debugPrint(
        '[dsh-resume] $reason: link in ${link.status.phase.name}, observing up to ${widget.connectingGraceTimeout.inMilliseconds}ms',
      );
      final recovered = await _waitForLinkConnected(link, seq: seq);
      if (!mounted || seq != _resumeSeq) return;
      if (ref.read(activeHostProvider) != host) return;
      if (!recovered) {
        debugPrint('[dsh-resume] $reason: link stayed ${link.status.phase.name}, triggering fast soft reboot');
        hardResetConnectionStack(ref, reason: '${reason}_not_connected', fastRelay: true);
        return;
      }
    }

    final liveClient = ref.read(activeConnectionProvider).value?.client ?? link.currentClient;
    if (liveClient == null || liveClient.mux.state == DshConnectionState.closed) {
      debugPrint('[dsh-resume] $reason: client closed before probe, triggering fast soft reboot');
      hardResetConnectionStack(ref, reason: '${reason}_not_connected', fastRelay: true);
      return;
    }

    try {
      // Real business RPC probe with 600ms hard timeout instead of trusting local socket flags.
      await liveClient.listSessions().timeout(widget.shortProbeTimeout);
      if (!mounted || seq != _resumeSeq) return;
      debugPrint('[dsh-resume] $reason: RPC probe succeeded, keeping live connection and catching up active chat');
      unawaited(ref.read(sessionsProvider.notifier).refresh().catchError((_) {}));
      _catchUpActiveSession();
    } catch (e) {
      if (!mounted || seq != _resumeSeq) return;
      debugPrint('[dsh-resume] $reason: RPC probe failed ($e), triggering fast soft reboot');
      hardResetConnectionStack(ref, reason: '${reason}_rpc_dead', fastRelay: true);
    }
  }

  /// Trigger an in-place delta catch-up (`resync`) ONLY when the active chat
  /// actually lost its stream or control readiness — never force a redundant
  /// resync on a healthy live connection (which flashes the sync banner).
  void _catchUpActiveSession() {
    try {
      final sid = ref.read(currentSessionProvider);
      if (sid == null || sid.isEmpty) return;
      final chat = ref.read(chatProvider(sid));
      if ((chat.streamLost || !chat.controlReady) && !chat.resyncing) {
        unawaited(ref.read(chatProvider(sid).notifier).resync().catchError((_) => false));
      }
    } catch (_) {
      // Best-effort catch-up; ignore if chat provider is unmounted in isolated tests.
    }
  }

  Future<bool> _waitForLinkConnected(HostLink link, {required int seq}) async {
    if (link.status.isConnected) return true;
    if (link.status.phase == HostLinkPhase.failed) return false;
    final completer = Completer<bool>();
    late final StreamSubscription<HostLinkStatus> sub;
    final timer = Timer(widget.connectingGraceTimeout, () {
      if (!completer.isCompleted) completer.complete(false);
    });
    sub = link.statuses.listen(
      (status) {
        if (!mounted || seq != _resumeSeq) {
          if (!completer.isCompleted) completer.complete(false);
          return;
        }
        if (status.isConnected) {
          if (!completer.isCompleted) completer.complete(true);
        } else if (status.phase == HostLinkPhase.failed) {
          if (!completer.isCompleted) completer.complete(false);
        }
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(false);
      },
      onError: (_) {
        if (!completer.isCompleted) completer.complete(false);
      },
    );
    try {
      return await completer.future;
    } finally {
      timer.cancel();
      await sub.cancel();
    }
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
