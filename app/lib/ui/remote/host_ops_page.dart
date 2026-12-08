import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart' show DshClient, DshHttpResponse;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/status_chip.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';

const String kHostOpsApiPath = '/api/dsh-go-effort/host-ops';

/// Snapshot of the remote desktop DSH host returned by the host-ops plugin.
class HostOpsStatus {
  const HostOpsStatus({
    required this.bootId,
    required this.hostName,
    required this.platform,
    required this.uptimeSec,
    required this.installed,
    required this.currentVersion,
    required this.channel,
    required this.latestVersion,
    required this.releaseDate,
    required this.hasUpdate,
    required this.updateCheckError,
    required this.pendingReadyToInstall,
    required this.pendingVersion,
    required this.pendingFileName,
    required this.activeSessionsCount,
    required this.connectedUiClients,
    required this.restarting,
    this.pendingRestartActive = false,
    this.pendingRestartWaitedSec = 0,
    this.pendingRestartRemainingCount = 0,
    this.lastResumeCount = 0,
  });

  final String bootId;
  final String hostName;
  final String platform;
  final int uptimeSec;
  final bool installed;
  final String? currentVersion;
  final String channel;
  final String? latestVersion;
  final String? releaseDate;
  final bool hasUpdate;
  final String? updateCheckError;
  final bool pendingReadyToInstall;
  final String? pendingVersion;
  final String? pendingFileName;
  final int activeSessionsCount;
  final int connectedUiClients;
  final bool restarting;
  final bool pendingRestartActive;
  final int pendingRestartWaitedSec;
  final int pendingRestartRemainingCount;
  final int lastResumeCount;

  factory HostOpsStatus.fromJson(Map<String, Object?> json) {
    final pending = json['pendingUpdate'] is Map
        ? (json['pendingUpdate']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final active = json['activeSessions'] is Map
        ? (json['activeSessions']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final pendingRestart = json['pendingRestart'] is Map
        ? (json['pendingRestart']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final lastResume = json['lastResumeReport'] is Map
        ? (json['lastResumeReport']! as Map).cast<String, Object?>()
        : const <String, Object?>{};

    String? str(Object? v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    int numVal(Object? v) => v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;

    return HostOpsStatus(
      bootId: str(json['bootId']) ?? '',
      hostName: str(json['hostName']) ?? '电脑端主机',
      platform: str(json['platform']) ?? '',
      uptimeSec: numVal(json['uptimeSec']),
      installed: json['installed'] != false,
      currentVersion: str(json['currentVersion']),
      channel: str(json['channel']) ?? 'stable',
      latestVersion: str(json['latestVersion']),
      releaseDate: str(json['releaseDate']),
      hasUpdate: json['hasUpdate'] == true,
      updateCheckError: str(json['updateCheckError']),
      pendingReadyToInstall: pending['readyToInstall'] == true,
      pendingVersion: str(pending['version']),
      pendingFileName: str(pending['fileName']),
      activeSessionsCount: numVal(active['count']),
      connectedUiClients: numVal(json['connectedUiClients']),
      restarting: json['restarting'] == true,
      pendingRestartActive: pendingRestart['active'] == true,
      pendingRestartWaitedSec: numVal(pendingRestart['waitedSec']),
      pendingRestartRemainingCount: numVal(pendingRestart['remainingActiveCount']),
      lastResumeCount: numVal(lastResume['resumedCount']),
    );
  }
}

class HostOpsActionResult {
  const HostOpsActionResult({
    required this.ok,
    required this.message,
    this.blocked = false,
    this.queued = false,
    this.cancelled = false,
    this.savedResumeCount = 0,
    this.code,
    this.bootId,
    this.notifiedClients = 0,
    this.activeSessionsCount = 0,
  });

  final bool ok;
  final String message;
  final bool blocked;
  final bool queued;
  final bool cancelled;
  final int savedResumeCount;
  final String? code;
  final String? bootId;
  final int notifiedClients;
  final int activeSessionsCount;

  factory HostOpsActionResult.fromJson(Map<String, Object?> json) {
    final active = json['activeSessions'] is Map
        ? (json['activeSessions']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    return HostOpsActionResult(
      ok: json['ok'] == true,
      message: (json['message']?.toString().trim().isNotEmpty ?? false)
          ? json['message'].toString().trim()
          : (json['ok'] == true ? '操作已执行' : '操作失败'),
      blocked: json['blocked'] == true,
      queued: json['queued'] == true,
      cancelled: json['cancelled'] == true,
      savedResumeCount: (json['savedResumeCount'] is num) ? (json['savedResumeCount']! as num).toInt() : 0,
      code: json['code']?.toString(),
      bootId: json['bootId']?.toString(),
      notifiedClients: (json['notifiedClients'] is num) ? (json['notifiedClients']! as num).toInt() : 0,
      activeSessionsCount: (active['count'] is num) ? (active['count']! as num).toInt() : 0,
    );
  }
}

class HostOpsClient {
  const HostOpsClient(this._client);

  final DshClient _client;

  Map<String, Object?> _decodeObject(DshHttpResponse resp) {
    if (resp.statusCode == 404 || resp.statusCode == 405) {
      throw const HostOpsException(
        '电脑端尚未加载新版维护接口，请先在电脑端重启一次 DeepSeek Harness 后再试。',
      );
    }
    final raw = resp.text.trim();
    if (raw.isEmpty) {
      throw HostOpsException('电脑端返回空响应（状态码 ${resp.statusCode}）');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw HostOpsException('电脑端返回格式异常（状态码 ${resp.statusCode}）');
    }
    return decoded.cast<String, Object?>();
  }

  Future<HostOpsStatus> fetchStatus({bool checkUpdate = false}) async {
    final path = checkUpdate ? '$kHostOpsApiPath?checkUpdate=1' : kHostOpsApiPath;
    final resp = await _client.connection.get(path, timeout: const Duration(seconds: 12));
    final data = _decodeObject(resp);
    if (resp.statusCode >= 400 && data['ok'] != true) {
      throw HostOpsException(data['message']?.toString() ?? '获取电脑端状态失败（${resp.statusCode}）');
    }
    return HostOpsStatus.fromJson(data);
  }

  Future<HostOpsActionResult> reloadUi() async {
    final resp = await _client.connection.postJson(
      kHostOpsApiPath,
      const {'action': 'reload', 'reason': 'dsh-go'},
      timeout: const Duration(seconds: 10),
    );
    final data = _decodeObject(resp);
    return HostOpsActionResult.fromJson(data);
  }

  Future<HostOpsActionResult> restartHost({
    bool force = false,
    bool waitForIdle = false,
    bool autoResume = true,
  }) async {
    final resp = await _client.connection.postJson(
      kHostOpsApiPath,
      {
        'action': 'restart',
        'force': force,
        'waitForIdle': waitForIdle,
        if (waitForIdle) 'mode': 'wait',
        'autoResume': autoResume,
      },
      timeout: const Duration(seconds: 10),
    );
    final data = _decodeObject(resp);
    return HostOpsActionResult.fromJson(data);
  }

  Future<HostOpsActionResult> cancelPendingRestart() async {
    final resp = await _client.connection.postJson(
      kHostOpsApiPath,
      const {'action': 'cancel-restart'},
      timeout: const Duration(seconds: 10),
    );
    final data = _decodeObject(resp);
    return HostOpsActionResult.fromJson(data);
  }
}

enum _RestartDialogChoice { cancel, waitForIdle, forceWithResume }

class HostOpsException implements Exception {
  const HostOpsException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Native DSH Go screen to check desktop updates, soft-reload desktop UI,
/// and safely restart DeepSeek Harness on the connected computer.
class HostOpsPage extends ConsumerStatefulWidget {
  const HostOpsPage({super.key});

  @override
  ConsumerState<HostOpsPage> createState() => _HostOpsPageState();
}

class _HostOpsPageState extends ConsumerState<HostOpsPage> {
  HostOpsStatus? _status;
  bool _loading = false;
  bool _busyAction = false;
  bool _waitingReconnect = false;
  String? _error;
  String? _notice;
  Timer? _reconnectTimer;
  Timer? _drainPollTimer;
  DateTime? _reconnectDeadline;
  String? _bootIdBeforeRestart;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadStatus(checkUpdate: true));
    });
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _drainPollTimer?.cancel();
    super.dispose();
  }

  DshClient? _currentClient() {
    final host = ref.read(activeHostProvider);
    if (host.isLocal) return null;
    return ref.read(activeConnectionProvider).value?.client;
  }

  Future<void> _loadStatus({bool checkUpdate = false, bool silent = false}) async {
    final client = _currentClient();
    if (client == null) {
      if (!silent && mounted) {
        setState(() {
          _loading = false;
          _error = ref.read(activeHostProvider).isLocal
              ? '当前连接的是手机本地引擎，请先切换到电脑端远程主机。'
              : '当前尚未连上电脑端主机，请稍候重连后再试。';
        });
      }
      return;
    }

    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final st = await HostOpsClient(client).fetchStatus(checkUpdate: checkUpdate);
      if (!mounted) return;
      setState(() {
        _status = st;
        _loading = false;
        _error = null;
        if (checkUpdate && !silent) {
          _notice = st.hasUpdate
              ? '检测到官方新版本 ${st.latestVersion}（当前 ${st.currentVersion ?? "未知"}）'
              : (st.updateCheckError != null
                  ? '版本检查未完成：${st.updateCheckError}'
                  : '检查完成，电脑端当前已是最新稳定版（${st.currentVersion ?? "未知"}）');
        }
      });
      if (st.pendingRestartActive) {
        _bootIdBeforeRestart ??= st.bootId;
        _startDrainPolling();
      } else {
        _drainPollTimer?.cancel();
      }
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (!silent) _error = err.toString();
      });
    }
  }

  Future<void> _handleReloadUi() async {
    final client = _currentClient();
    if (client == null || _busyAction) return;
    setState(() {
      _busyAction = true;
      _error = null;
      _notice = null;
    });
    try {
      final res = await HostOpsClient(client).reloadUi();
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _notice = res.message;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _error = err.toString();
      });
    }
  }

  Future<void> _handleWaitRestartTap() async {
    final client = _currentClient();
    if (client == null || _busyAction || _waitingReconnect) return;
    await _executeRestart(force: false, waitForIdle: true);
  }

  Future<void> _handleCancelPendingRestart() async {
    final client = _currentClient();
    if (client == null || _busyAction) return;
    setState(() {
      _busyAction = true;
      _error = null;
      _notice = null;
    });
    try {
      final res = await HostOpsClient(client).cancelPendingRestart();
      if (!mounted) return;
      _drainPollTimer?.cancel();
      setState(() {
        _busyAction = false;
        _notice = res.message;
      });
      await _loadStatus(checkUpdate: false, silent: true);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _error = err.toString();
      });
    }
  }

  Future<void> _handleRestartTap() async {
    final client = _currentClient();
    if (client == null || _busyAction || _waitingReconnect) return;

    final activeCount = _status?.activeSessionsCount ?? 0;
    final hasPending = _status?.pendingReadyToInstall == true;
    final choice = await _showRestartConfirmDialog(
      activeCount: activeCount,
      hasPendingUpdate: hasPending,
      isForceRetry: false,
    );
    if (choice == null || choice == _RestartDialogChoice.cancel || !mounted) return;

    if (choice == _RestartDialogChoice.waitForIdle) {
      await _executeRestart(force: false, waitForIdle: true);
    } else {
      await _executeRestart(force: activeCount > 0, waitForIdle: false);
    }
  }

  Future<void> _executeRestart({required bool force, bool waitForIdle = false}) async {
    final client = _currentClient();
    if (client == null) return;
    setState(() {
      _busyAction = true;
      _error = null;
      _notice = null;
    });
    try {
      final res = await HostOpsClient(client).restartHost(
        force: force,
        waitForIdle: waitForIdle,
        autoResume: true,
      );
      if (!mounted) return;

      if (res.blocked && !force) {
        setState(() => _busyAction = false);
        final choice = await _showRestartConfirmDialog(
          activeCount: res.activeSessionsCount > 0 ? res.activeSessionsCount : 1,
          hasPendingUpdate: _status?.pendingReadyToInstall == true,
          isForceRetry: true,
        );
        if (!mounted || choice == null || choice == _RestartDialogChoice.cancel) return;
        if (choice == _RestartDialogChoice.waitForIdle) {
          await _executeRestart(force: false, waitForIdle: true);
        } else {
          await _executeRestart(force: true, waitForIdle: false);
        }
        return;
      }

      if (!res.ok) {
        setState(() {
          _busyAction = false;
          _error = res.message;
        });
        return;
      }

      _bootIdBeforeRestart = res.bootId ?? _status?.bootId;
      if (res.queued) {
        setState(() {
          _busyAction = false;
          _notice = res.message;
        });
        await _loadStatus(checkUpdate: false, silent: true);
        _startDrainPolling();
        return;
      }

      _drainPollTimer?.cancel();
      setState(() {
        _busyAction = false;
        _waitingReconnect = true;
        _notice = res.message;
      });
      _startReconnectPolling();
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _error = err.toString();
      });
    }
  }

  void _startDrainPolling() {
    if (_drainPollTimer?.isActive == true) return;
    _drainPollTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (!mounted || _waitingReconnect) {
        timer.cancel();
        return;
      }
      final client = _currentClient();
      if (client == null) {
        // 排队等待期间电脑端已自动开始重启导致短暂断连，平滑切入重启重连轮询
        timer.cancel();
        if (mounted) {
          setState(() {
            _waitingReconnect = true;
            _notice = '在途任务已收尾，电脑端正在自动重启，请稍候重连…';
          });
          _startReconnectPolling();
        }
        return;
      }
      try {
        final st = await HostOpsClient(client).fetchStatus(checkUpdate: false);
        if (!mounted) return;
        if (_bootIdBeforeRestart != null && _bootIdBeforeRestart!.isNotEmpty && st.bootId != _bootIdBeforeRestart) {
          timer.cancel();
          setState(() {
            _status = st;
            _error = null;
            _notice = '所有在途任务完成后，电脑端已自动重启并重连成功（当前版本 ${st.currentVersion ?? "未知"}）。';
          });
          return;
        }
        if (st.restarting) {
          timer.cancel();
          setState(() {
            _status = st;
            _waitingReconnect = true;
            _notice = '在途任务已全部收尾，电脑端正在自动重启，请稍候约 10～20 秒…';
          });
          _startReconnectPolling();
          return;
        }
        setState(() => _status = st);
        if (!st.pendingRestartActive) {
          timer.cancel();
        }
      } catch (_) {
        // 排队触发重启瞬间可能请求失败，切入重连监控
        timer.cancel();
        if (mounted) {
          setState(() {
            _waitingReconnect = true;
            _notice = '电脑端已触发自动重启，正在等待恢复连接…';
          });
          _startReconnectPolling();
        }
      }
    });
  }

  void _startReconnectPolling() {
    _reconnectTimer?.cancel();
    _reconnectDeadline = DateTime.now().add(const Duration(seconds: 65));
    _reconnectTimer = Timer.periodic(const Duration(milliseconds: 2500), (timer) async {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_reconnectDeadline != null && DateTime.now().isAfter(_reconnectDeadline!)) {
        timer.cancel();
        setState(() {
          _waitingReconnect = false;
          _notice = '等待超时，请点击「检查更新 / 刷新状态」确认电脑端是否已重连。';
        });
        return;
      }

      final client = _currentClient();
      if (client == null) return;
      try {
        final st = await HostOpsClient(client).fetchStatus(checkUpdate: false);
        if (!mounted) return;
        if (_bootIdBeforeRestart == null || _bootIdBeforeRestart!.isEmpty || st.bootId != _bootIdBeforeRestart) {
          timer.cancel();
          setState(() {
            _status = st;
            _waitingReconnect = false;
            _error = null;
            _notice = '电脑端已重启并自动重连成功（当前版本 ${st.currentVersion ?? "未知"}）。';
          });
        }
      } catch (_) {
        // Expected while desktop app is restarting.
      }
    });
  }

  Future<_RestartDialogChoice?> _showRestartConfirmDialog({
    required int activeCount,
    required bool hasPendingUpdate,
    required bool isForceRetry,
  }) {
    final colors = DshColors.of(context);
    final hasBusy = activeCount > 0;
    final title = hasBusy ? '检测到正在运行的任务' : '确认重启电脑端 DSH？';
    final body = hasBusy
        ? '电脑端当前有 $activeCount 个任务正在执行。\n推荐选择「等任务完后重启」（0 打断）；如确需立刻重启，系统会为在途对话自动保存断点并在 15 秒醒来后自动续跑。'
        : (hasPendingUpdate
            ? '电脑端已有官方更新包下载就绪。重启后将自动应用更新并重新拉起，手机连接会短暂断开约 10～20 秒后自动恢复。'
            : '将安全退出并自动重新打开电脑端 DeepSeek Harness，手机连接会短暂断开约 10～20 秒后自动重连。');

    return showDialog<_RestartDialogChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_RestartDialogChoice.cancel),
            child: const Text('取消'),
          ),
          if (hasBusy)
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(_RestartDialogChoice.waitForIdle),
              child: const Text('等任务完后重启（推荐）'),
            ),
          if (hasBusy)
            TextButton(
              style: TextButton.styleFrom(foregroundColor: colors.danger),
              onPressed: () => Navigator.of(ctx).pop(_RestartDialogChoice.forceWithResume),
              child: const Text('立刻重启并自动续跑'),
            )
          else
            FilledButton(
              style: isForceRetry
                  ? FilledButton.styleFrom(backgroundColor: colors.danger, foregroundColor: Colors.white)
                  : null,
              onPressed: () => Navigator.of(ctx).pop(_RestartDialogChoice.forceWithResume),
              child: const Text('确认重启'),
            ),
        ],
      ),
    );
  }

  String _formatUptime(int seconds) {
    if (seconds < 60) return '$seconds 秒';
    final minutes = seconds ~/ 60;
    if (minutes < 60) return '$minutes 分钟';
    final hours = minutes ~/ 60;
    final remMin = minutes % 60;
    if (hours < 24) return '$hours 小时 $remMin 分钟';
    final days = hours ~/ 24;
    final remHours = hours % 24;
    return '$days 天 $remHours 小时';
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(activeHostProvider);
    final conn = ref.watch(activeConnectionProvider);
    final colors = DshColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isRemoteConnected = !host.isLocal && conn.value?.client != null;
    final st = _status;

    final StatusTone statusTone;
    final String statusLabel;
    if (_waitingReconnect) {
      statusTone = StatusTone.busy;
      statusLabel = '重启重连中';
    } else if (st?.pendingRestartActive == true) {
      statusTone = StatusTone.warn;
      statusLabel = '排队等空闲重启';
    } else if (host.isLocal) {
      statusTone = StatusTone.idle;
      statusLabel = '未切到电脑端';
    } else if (!isRemoteConnected) {
      statusTone = StatusTone.error;
      statusLabel = '连接已断开';
    } else if (st?.hasUpdate == true || st?.pendingReadyToInstall == true) {
      statusTone = StatusTone.warn;
      statusLabel = '有可用更新';
    } else {
      statusTone = StatusTone.ok;
      statusLabel = '在线正常';
    }

    return AppPage.list(
      title: '电脑端更新与重启',
      children: [
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_waitingReconnect)
                    const Padding(
                      padding: EdgeInsets.only(top: 2, right: 10),
                      child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(top: 1, right: 8),
                      child: Icon(Icons.info_outline_rounded, size: 18, color: scheme.primary),
                    ),
                  Expanded(
                    child: Text(_notice!, style: Theme.of(context).textTheme.bodyMedium),
                  ),
                ],
              ),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.dangerContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1, right: 8),
                    child: Icon(Icons.error_outline_rounded, size: 18, color: colors.onDangerContainer),
                  ),
                  Expanded(
                    child: Text(
                      _error!,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.onDangerContainer),
                    ),
                  ),
                ],
              ),
            ),
          ),
        SettingsSection(
          title: '电脑端状态',
          children: [
            SettingsTile(
              icon: Icons.computer_rounded,
              tint: 6,
              title: st?.hostName ?? (host.isLocal ? '当前为手机本地模式' : host.name),
              subtitle: host.isLocal ? '请先在左侧切换连接到电脑端主机' : '远程联动接口 · ${st?.channel ?? "stable"} 通道',
              value: StatusChip(tone: statusTone, label: statusLabel),
            ),
            SettingsTile(
              icon: Icons.verified_outlined,
              tint: 6,
              title: '电脑端当前版本',
              value: Text(
                _loading && st == null ? '读取中…' : (st?.currentVersion ?? '未知'),
                style: AppType.tabular(Theme.of(context).textTheme.bodyMedium!),
              ),
            ),
            SettingsTile(
              icon: Icons.system_update_alt_rounded,
              tint: 6,
              title: '官方最新版本',
              subtitle: st?.pendingReadyToInstall == true
                  ? '更新包 ${st?.pendingVersion ?? ""} 已下载就绪，重启电脑端即可生效'
                  : (st?.updateCheckError != null ? '检查失败：${st!.updateCheckError}' : null),
              value: _loading
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(
                      st?.latestVersion ?? '未获取',
                      style: AppType.tabular(Theme.of(context).textTheme.bodyMedium!).copyWith(
                        color: st?.hasUpdate == true ? colors.warning : null,
                        fontWeight: st?.hasUpdate == true ? FontWeight.w600 : null,
                      ),
                    ),
            ),
            if (st != null)
              SettingsTile(
                icon: Icons.monitor_heart_outlined,
                tint: 6,
                title: '运行概况',
                subtitle: st.pendingRestartActive
                    ? '⏳ 排队重启中 · 已等 ${st.pendingRestartWaitedSec} 秒 · 剩余 ${st.pendingRestartRemainingCount} 个任务'
                    : (st.lastResumeCount > 0
                        ? '活跃任务 ${st.activeSessionsCount} 个 · 上次强重启已自动续跑 ${st.lastResumeCount} 个会话'
                        : '活跃任务 ${st.activeSessionsCount} 个 · 桌面打开窗口 ${st.connectedUiClients} 个'),
                value: Text('已运行 ${_formatUptime(st.uptimeSec)}'),
              ),
          ],
        ),
        SettingsSection(
          title: '远程维护操作',
          children: [
            SettingsTile(
              icon: Icons.sync_rounded,
              tint: 5,
              title: '检查更新与刷新状态',
              subtitle: '联网对比官方最新稳定版，并刷新活跃任务数',
              onTap: (!isRemoteConnected || _loading || _busyAction || _waitingReconnect)
                  ? null
                  : () => unawaited(_loadStatus(checkUpdate: true)),
            ),
            SettingsTile(
              icon: Icons.refresh_rounded,
              tint: 4,
              title: '刷新电脑端界面（0 打断）',
              subtitle: '仅原地刷新桌面端页面，后台模型与工具任务不中断',
              onTap: (!isRemoteConnected || _busyAction || _waitingReconnect)
                  ? null
                  : () => unawaited(_handleReloadUi()),
            ),
            if (st?.pendingRestartActive == true)
              SettingsTile(
                icon: Icons.cancel_schedule_send_rounded,
                tint: 0,
                title: '取消排队重启',
                subtitle: '当前正在等 ${st!.pendingRestartRemainingCount} 个在途任务收尾（已等 ${st.pendingRestartWaitedSec} 秒），点此取消计划',
                onTap: (!isRemoteConnected || _busyAction || _waitingReconnect)
                    ? null
                    : () => unawaited(_handleCancelPendingRestart()),
              )
            else
              SettingsTile(
                icon: Icons.schedule_send_rounded,
                tint: 2,
                title: '等任务完后自动重启（推荐 · 不打断）',
                subtitle: (st?.activeSessionsCount ?? 0) > 0
                    ? '当前有 ${st!.activeSessionsCount} 个在途任务，全部自然收尾后自动重启'
                    : '当前空闲，点击将立刻安全重启电脑端',
                onTap: (!isRemoteConnected || _busyAction || _waitingReconnect)
                    ? null
                    : () => unawaited(_handleWaitRestartTap()),
              ),
            SettingsTile(
              icon: Icons.restart_alt_rounded,
              tint: 0,
              title: '重启电脑端 DSH',
              subtitle: st?.pendingReadyToInstall == true
                  ? '优雅退出并自动应用已下载更新（有任务时可选排队或醒来自动续跑）'
                  : '安全退出并自动重新拉起（有任务时可选排队或醒来自动续跑）',
              onTap: (!isRemoteConnected || _busyAction || _waitingReconnect)
                  ? null
                  : () => unawaited(_handleRestartTap()),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Text(
            '提示：你也可以在任意对话里直接发送 /dsh-host status、/dsh-host reload、/dsh-host restart wait（不打断排队重启）或 /dsh-host cancel。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
