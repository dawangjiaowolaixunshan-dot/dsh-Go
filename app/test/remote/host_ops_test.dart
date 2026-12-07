import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_app/ui/remote/host_ops_page.dart';

void main() {
  test('HostOpsStatus.fromJson parses full desktop status payload', () {
    final status = HostOpsStatus.fromJson({
      'ok': true,
      'bootId': 'abc123',
      'hostName': 'Mac-Studio.local',
      'platform': 'darwin',
      'uptimeSec': 3725,
      'installed': true,
      'currentVersion': '0.2.2-rc.5',
      'channel': 'stable',
      'latestVersion': '0.2.3',
      'releaseDate': '2026-12-07T08:00:00.000Z',
      'hasUpdate': true,
      'pendingUpdate': {
        'exists': true,
        'fileName': 'deepseek-harness-0.2.3-mac-arm64.zip',
        'version': '0.2.3',
        'readyToInstall': true,
      },
      'activeSessions': {
        'count': 2,
        'ids': ['s1', 's2'],
      },
      'connectedUiClients': 1,
      'restarting': false,
    });

    expect(status.bootId, 'abc123');
    expect(status.hostName, 'Mac-Studio.local');
    expect(status.currentVersion, '0.2.2-rc.5');
    expect(status.latestVersion, '0.2.3');
    expect(status.hasUpdate, isTrue);
    expect(status.pendingReadyToInstall, isTrue);
    expect(status.pendingVersion, '0.2.3');
    expect(status.activeSessionsCount, 2);
    expect(status.connectedUiClients, 1);
  });

  test('HostOpsActionResult.fromJson parses active session block response', () {
    final res = HostOpsActionResult.fromJson({
      'ok': false,
      'blocked': true,
      'code': 'ACTIVE_SESSIONS',
      'message': '检测到电脑端当前有 1 个对话正在运行',
      'activeSessions': {'count': 1, 'ids': ['s1']},
    });

    expect(res.ok, isFalse);
    expect(res.blocked, isTrue);
    expect(res.code, 'ACTIVE_SESSIONS');
    expect(res.activeSessionsCount, 1);
    expect(res.message, contains('1 个对话'));
  });
}
