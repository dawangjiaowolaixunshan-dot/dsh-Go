import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dsh_remote/dsh_remote.dart';
import 'package:dsh_app/remote/relay/network_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const localModes = [
    RemoteTransportMode.lan,
    RemoteTransportMode.p2p,
    RemoteTransportMode.relay,
  ];

  test('Wi-Fi and Ethernet prefer LAN, P2P, Relay (skipping slow TURN)', () {
    for (final type in [ConnectivityResult.wifi, ConnectivityResult.ethernet]) {
      expect(remoteNetworkRoute([type]), RemoteNetworkRoute.local);
      expect(transportsForRemoteRoute(remoteNetworkRoute([type])), localModes);
    }
  });
  test('confirmed cellular goes straight to Relay without WebRTC stall', () {
    expect(remoteNetworkRoute([ConnectivityResult.mobile, ConnectivityResult.vpn]), RemoteNetworkRoute.remote);
    expect(transportsForRemoteRoute(remoteNetworkRoute([ConnectivityResult.mobile])), [
      RemoteTransportMode.relay,
    ]);
  });
  test('unknown, offline and VPN hints keep LAN and P2P reachable', () {
    for (final interfaces in <List<ConnectivityResult>>[
      [],
      [ConnectivityResult.none],
      [ConnectivityResult.vpn],
      [ConnectivityResult.other],
    ]) {
      expect(transportsForRemoteRoute(remoteNetworkRoute(interfaces)), localModes);
    }
  });
}
