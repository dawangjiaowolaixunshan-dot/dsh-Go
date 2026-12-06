import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Monotonically increasing epoch for the remote connection stack.
///
/// Bumping this forces `relayBackendProvider` (including its `RemoteAccount`
/// and `dart:io` `HttpClient` pool), `hostLinkProvider`, `remoteConnectionProvider`,
/// `sessionsProvider`, and `chatProvider` to discard stale state and rebuild
/// cleanly — equivalent to a cold start without killing the process.
class ConnectionEpochController extends Notifier<int> {
  String? _lastReason;

  String? get lastReason => _lastReason;

  @override
  int build() => 0;

  int bump(String reason) {
    _lastReason = reason;
    final next = state + 1;
    state = next;
    debugPrint('[dsh-resume] connectionEpoch -> $next (reason=$reason)');
    return next;
  }
}

final connectionEpochProvider = NotifierProvider<ConnectionEpochController, int>(
  ConnectionEpochController.new,
);

/// One-shot flag telling the next relay connection to skip WebRTC (LAN/P2P/TURN)
/// probing and connect straight over Relay WSS + Noise IK for fast resume recovery.
class FastRelayResumeController extends Notifier<bool> {
  @override
  bool build() => false;

  void armOnce() {
    state = true;
  }

  bool consume() {
    if (!state) return false;
    state = false;
    return true;
  }

  void clear() {
    if (state) state = false;
  }
}

final fastRelayResumeProvider = NotifierProvider<FastRelayResumeController, bool>(
  FastRelayResumeController.new,
);

/// Triggers an epoch-isolated soft cold reboot of the remote connection stack.
void hardResetConnectionStack(
  WidgetRef ref, {
  required String reason,
  bool fastRelay = true,
}) {
  if (fastRelay) {
    ref.read(fastRelayResumeProvider.notifier).armOnce();
  }
  ref.read(connectionEpochProvider.notifier).bump(reason);
}

/// `Ref` variant for controllers and providers.
void hardResetConnectionStackRef(
  Ref ref, {
  required String reason,
  bool fastRelay = true,
}) {
  if (fastRelay) {
    ref.read(fastRelayResumeProvider.notifier).armOnce();
  }
  ref.read(connectionEpochProvider.notifier).bump(reason);
}
