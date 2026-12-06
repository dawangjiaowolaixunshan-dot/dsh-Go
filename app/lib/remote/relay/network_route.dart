import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_remote/dsh_remote.dart' as remote;

enum RemoteNetworkRoute { local, remote, unknown }

RemoteNetworkRoute remoteNetworkRoute(List<ConnectivityResult> interfaces) {
  if (interfaces.contains(ConnectivityResult.wifi) || interfaces.contains(ConnectivityResult.ethernet)) {
    return RemoteNetworkRoute.local;
  }
  if (interfaces.contains(ConnectivityResult.mobile)) {
    return RemoteNetworkRoute.remote;
  }
  return RemoteNetworkRoute.unknown;
}

/// Interface hints only; ICE validates actual reachability and the selected path.
/// Confirmed cellular skips WebRTC probing and goes straight to Relay so
/// reconnects never stall on NAT traversal; Wi-Fi / Ethernet / unknown try
/// LAN and P2P directly without the extra TURN fallback round-trip.
List<remote.RemoteTransportMode> transportsForRemoteRoute(RemoteNetworkRoute route) =>
    route == RemoteNetworkRoute.remote
    ? const [remote.RemoteTransportMode.relay]
    : const [remote.RemoteTransportMode.lan, remote.RemoteTransportMode.p2p, remote.RemoteTransportMode.relay];

Future<RemoteNetworkRoute> resolveRemoteNetworkRoute() async {
  try {
    return remoteNetworkRoute(await Connectivity().checkConnectivity().timeout(const Duration(seconds: 2)));
  } catch (_) {
    return RemoteNetworkRoute.unknown;
  }
}
