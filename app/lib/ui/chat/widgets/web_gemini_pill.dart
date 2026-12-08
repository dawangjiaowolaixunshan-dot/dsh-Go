import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/connection_state.dart';
import '../../common/segmented_pill.dart';

/// Models available inside the Google AI Ultra Gemini web free pool.
enum WebGeminiModel {
  carbon('carbon', '4 Carbon', 'Carbon', '代码与复杂工作', 'Coding & complex tasks'),
  neon('neon', '4 Neon', 'Neon', '更深入的分析', 'Deeper analysis'),
  hydrogen('hydrogen', '4 Hydrogen', 'Hydrogen', '高速日常处理', 'Fast daily help'),
  auto('auto', '自动', 'Auto', '按需求自动匹配', 'Auto route');

  const WebGeminiModel(this.id, this.nameZh, this.shortName, this.descZh, this.descEn);

  final String id;
  final String nameZh;
  final String shortName;
  final String descZh;
  final String descEn;

  String label(bool isEn) => isEn && this == WebGeminiModel.auto ? 'Auto' : nameZh;
  String desc(bool isEn) => isEn ? descEn : descZh;

  static WebGeminiModel? tryParse(String raw) {
    final lower = raw.trim().toLowerCase();
    for (final m in WebGeminiModel.values) {
      if (m.id == lower) return m;
    }
    return null;
  }
}

/// Real thinking levels available in the Gemini web model picker.
enum WebGeminiThinking {
  low('low', '低', 'Low'),
  medium('medium', '中', 'Med'),
  high('high', '高', 'High');

  const WebGeminiThinking(this.id, this.labelZh, this.labelEn);

  final String id;
  final String labelZh;
  final String labelEn;

  String label(bool isEn) => isEn ? labelEn : labelZh;

  static WebGeminiThinking? tryParse(String raw) {
    final lower = raw.trim().toLowerCase();
    for (final t in WebGeminiThinking.values) {
      if (t.id == lower) return t;
    }
    return null;
  }
}

class WebGeminiOutsourceState {
  const WebGeminiOutsourceState({
    this.enabled = false,
    this.model = WebGeminiModel.neon,
    this.thinking = WebGeminiThinking.medium,
    this.webSearch = false,
    this.attachProject = false,
    this.onceOnly = true,
    this.keepHistory = false,
    this.browserConnected,
    this.probing = false,
    this.needsSync = false,
    this.syncError,
  });

  final bool enabled;
  final WebGeminiModel model;
  final WebGeminiThinking thinking;
  final bool webSearch;
  final bool attachProject;
  final bool onceOnly;
  final bool keepHistory;
  final bool? browserConnected;
  final bool probing;
  final bool needsSync;
  final String? syncError;

  bool get isActive => enabled;

  /// Compact badge label for model chips so users always know whether the turn
  /// uses the Web Gemini free pool or the Antigravity pool.
  String chipLabel(bool isEn) {
    final prefix = isEn ? 'Web Free' : '网页免费';
    final parts = <String>[prefix, model.shortName];
    if (model != WebGeminiModel.auto) {
      parts.add(thinking.label(isEn));
    }
    if (webSearch) {
      parts.add(isEn ? 'Web' : '联网');
    }
    if (attachProject) {
      parts.add(isEn ? 'Proj' : '带项目');
    }
    return parts.join(' · ');
  }

  String toCommandLine() {
    if (!enabled) {
      return '/web-gemini off once=${onceOnly ? 1 : 0} keep=${keepHistory ? 1 : 0} proj=${attachProject ? 1 : 0}';
    }
    return '/web-gemini on model=${model.id} thinking=${thinking.id} '
        'search=${webSearch ? 1 : 0} proj=${attachProject ? 1 : 0} once=${onceOnly ? 1 : 0} keep=${keepHistory ? 1 : 0}';
  }

  WebGeminiOutsourceState copyWith({
    bool? enabled,
    WebGeminiModel? model,
    WebGeminiThinking? thinking,
    bool? webSearch,
    bool? attachProject,
    bool? onceOnly,
    bool? keepHistory,
    bool? browserConnected,
    bool? probing,
    bool? needsSync,
    String? syncError,
    bool clearSyncError = false,
  }) => WebGeminiOutsourceState(
    enabled: enabled ?? this.enabled,
    model: model ?? this.model,
    thinking: thinking ?? this.thinking,
    webSearch: webSearch ?? this.webSearch,
    attachProject: attachProject ?? this.attachProject,
    onceOnly: onceOnly ?? this.onceOnly,
    keepHistory: keepHistory ?? this.keepHistory,
    browserConnected: browserConnected ?? this.browserConnected,
    probing: probing ?? this.probing,
    needsSync: needsSync ?? this.needsSync,
    syncError: clearSyncError ? null : (syncError ?? this.syncError),
  );
}

const String kWebGeminiPendingKey = '__pending__';

class ParsedWebGeminiReply {
  const ParsedWebGeminiReply({
    this.hasTag = false,
    this.protocolVersion,
    this.enabled,
    this.model,
    this.thinking,
    this.webSearch,
    this.attachProject,
    this.onceOnly,
    this.keepHistory,
    this.browserConnected,
  });

  final bool hasTag;
  final int? protocolVersion;
  final bool? enabled;
  final WebGeminiModel? model;
  final WebGeminiThinking? thinking;
  final bool? webSearch;
  final bool? attachProject;
  final bool? onceOnly;
  final bool? keepHistory;
  final bool? browserConnected;
}

final _wgTagRe = RegExp(r'\[wg:([^\]]+)\]');

/// Parse machine-readable `[wg:...]` status tag or human-readable fallback from `/web-gemini` reply.
ParsedWebGeminiReply parseWebGeminiReply(String? text) {
  if (text == null || text.isEmpty) return const ParsedWebGeminiReply();
  final match = _wgTagRe.firstMatch(text);
  if (match != null) {
    final map = <String, String>{};
    for (final part in match.group(1)!.split(';')) {
      final idx = part.indexOf('=');
      if (idx > 0) {
        map[part.substring(0, idx).trim()] = part.substring(idx + 1).trim();
      }
    }
    bool? b(String key) {
      final v = map[key];
      if (v == null) return null;
      return v == '1' || v == 'true';
    }
    return ParsedWebGeminiReply(
      hasTag: true,
      protocolVersion: map['v'] == null ? null : int.tryParse(map['v']!),
      enabled: b('enabled'),
      model: map['model'] == null ? null : WebGeminiModel.tryParse(map['model']!),
      thinking: map['thinking'] == null ? null : WebGeminiThinking.tryParse(map['thinking']!),
      webSearch: b('search'),
      attachProject: b('proj'),
      onceOnly: b('once'),
      keepHistory: b('keep'),
      browserConnected: b('conn'),
    );
  }
  bool? conn;
  if (text.contains('已连接')) {
    conn = true;
  } else if (text.contains('未连接') || text.contains('未检测到连接')) {
    conn = false;
  }
  return ParsedWebGeminiReply(browserConnected: conn);
}

class WebGeminiOutsourceNotifier extends Notifier<Map<String, WebGeminiOutsourceState>> {
  @override
  Map<String, WebGeminiOutsourceState> build() => const {};

  String _key(String? sessionId) {
    final trimmed = sessionId?.trim() ?? '';
    return trimmed.isEmpty ? kWebGeminiPendingKey : trimmed;
  }

  WebGeminiOutsourceState stateFor(String? sessionId) {
    final k = _key(sessionId);
    final direct = state[k];
    if (direct != null) return direct;
    if (k != kWebGeminiPendingKey) {
      final pending = state[kWebGeminiPendingKey];
      if (pending != null && pending.enabled) return pending;
    }
    return const WebGeminiOutsourceState();
  }

  void _set(String key, WebGeminiOutsourceState next) {
    state = {...state, key: next};
  }

  Future<String?> updateConfig({
    required String? sessionId,
    bool? enabled,
    WebGeminiModel? model,
    WebGeminiThinking? thinking,
    bool? webSearch,
    bool? attachProject,
    bool? onceOnly,
    bool? keepHistory,
    bool syncHost = true,
  }) async {
    final k = _key(sessionId);
    final prev = stateFor(sessionId);
    final next = prev.copyWith(
      enabled: enabled,
      model: model,
      thinking: thinking,
      webSearch: webSearch,
      attachProject: attachProject,
      onceOnly: onceOnly,
      keepHistory: keepHistory,
      needsSync: k == kWebGeminiPendingKey,
      clearSyncError: true,
    );
    _set(k, next);
    if (k != kWebGeminiPendingKey && state.containsKey(kWebGeminiPendingKey)) {
      final copy = Map<String, WebGeminiOutsourceState>.from(state)..remove(kWebGeminiPendingKey);
      copy[k] = next;
      state = copy;
    }
    if (syncHost && k != kWebGeminiPendingKey) {
      final res = await _sendCommandWithCheck(k, next.toCommandLine(), activating: next.enabled);
      return res.error;
    }
    return null;
  }

  Future<void> disable(String? sessionId) => updateConfig(sessionId: sessionId, enabled: false);

  Future<void> probe(String? sessionId) async {
    final k = _key(sessionId);
    final prev = stateFor(sessionId);
    _set(k, prev.copyWith(probing: true, clearSyncError: true));
    try {
      if (k == kWebGeminiPendingKey) {
        final hasClient = ref.read(activeConnectionProvider).value?.client != null;
        _set(k, stateFor(sessionId).copyWith(probing: false, browserConnected: hasClient ? prev.browserConnected : false));
        return;
      }
      final res = await _sendCommandWithCheck(k, '/web-gemini probe', activating: false);
      final parsed = res.parsed;
      _set(
        k,
        stateFor(sessionId).copyWith(
          probing: false,
          enabled: parsed.enabled,
          model: parsed.model,
          thinking: parsed.thinking,
          webSearch: parsed.webSearch,
          attachProject: parsed.attachProject,
          onceOnly: parsed.onceOnly,
          keepHistory: parsed.keepHistory,
          browserConnected: parsed.browserConnected,
          syncError: res.error,
          clearSyncError: res.error == null,
        ),
      );
    } catch (_) {
      _set(k, stateFor(sessionId).copyWith(probing: false));
    }
  }

  /// Ensures pending Web Gemini selection is synced to host BEFORE sending a turn.
  /// Returns an error message if host rejected or runs an outdated plugin (so we
  /// NEVER silently fall back to consuming Antigravity quota).
  Future<String?> syncPendingBeforeSend(String sessionId) async {
    final pending = state[kWebGeminiPendingKey];
    final current = state[sessionId];
    WebGeminiOutsourceState? toSync;
    if (pending != null && pending.enabled) {
      toSync = pending.copyWith(needsSync: false, clearSyncError: true);
      final nextMap = Map<String, WebGeminiOutsourceState>.from(state)
        ..remove(kWebGeminiPendingKey)
        ..[sessionId] = toSync;
      state = nextMap;
    } else if (current != null && (current.needsSync || (current.enabled && current.syncError != null))) {
      toSync = current.copyWith(needsSync: false, clearSyncError: true);
      _set(sessionId, toSync);
    }
    if (toSync != null) {
      final res = await _sendCommandWithCheck(sessionId, toSync.toCommandLine(), activating: toSync.enabled);
      return res.error;
    }
    return null;
  }

  void consumeAfterSend(String sessionId) {
    final cur = state[sessionId];
    if (cur == null || !cur.enabled || !cur.onceOnly) return;
    _set(sessionId, cur.copyWith(enabled: false, needsSync: false, clearSyncError: true));
  }

  Future<({String? text, ParsedWebGeminiReply parsed, String? error})> _sendCommandWithCheck(
    String sessionId,
    String commandLine, {
    required bool activating,
  }) async {
    final client = ref.read(activeConnectionProvider).value?.client;
    if (client == null) {
      const err = '未连接到电脑端 DSH 主机，请检查连接后重试。';
      final latest = state[sessionId] ?? stateFor(sessionId);
      _set(sessionId, latest.copyWith(enabled: activating ? false : latest.enabled, syncError: err));
      return (text: null, parsed: const ParsedWebGeminiReply(), error: err);
    }
    try {
      final result = await client.executeCommand(sessionId, commandLine);
      final parsed = parseWebGeminiReply(result.text);
      String? err;
      if (!result.success) {
        final raw = (result.text ?? '').trim();
        err = raw.contains('未识别参数')
            ? '电脑端插件还是旧版，请重启一次电脑端 DSH 后再切换网页免费池。'
            : (raw.isEmpty ? '电脑端切换网页免费池失败。' : '电脑端切换失败：$raw');
      } else if (activating && (!parsed.hasTag || (parsed.protocolVersion ?? 0) < 6)) {
        err = '检测到电脑端尚未重启加载新版真直通插件（v0.6.0），请重启一次电脑端 DSH 后再使用。';
      }
      final latest = state[sessionId] ?? stateFor(sessionId);
      _set(
        sessionId,
        latest.copyWith(
          enabled: (activating && err != null) ? false : latest.enabled,
          browserConnected: parsed.browserConnected,
          needsSync: false,
          syncError: err,
          clearSyncError: err == null,
        ),
      );
      return (text: result.text, parsed: parsed, error: err);
    } catch (e) {
      final err = '向电脑端同步网页免费池失败：$e';
      final latest = state[sessionId] ?? stateFor(sessionId);
      _set(sessionId, latest.copyWith(enabled: activating ? false : latest.enabled, syncError: err));
      return (text: null, parsed: const ParsedWebGeminiReply(), error: err);
    }
  }
}

final webGeminiOutsourceProvider =
    NotifierProvider<WebGeminiOutsourceNotifier, Map<String, WebGeminiOutsourceState>>(
  WebGeminiOutsourceNotifier.new,
);

Color webGeminiAccentColor(BuildContext context) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return isDark ? const Color(0xFF34D399) : const Color(0xFF059669);
}

/// Lightweight active pill placed ABOVE the composer (in `_composerPills`, never
/// inside the text-input row) and ONLY shown when Web Gemini free pool is active.
class WebGeminiActiveCapsule extends ConsumerWidget {
  const WebGeminiActiveCapsule({
    super.key,
    required this.sessionId,
    required this.onTap,
    required this.onDisable,
  });

  final String? sessionId;
  final VoidCallback onTap;
  final VoidCallback onDisable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(webGeminiOutsourceProvider);
    final st = ref.read(webGeminiOutsourceProvider.notifier).stateFor(sessionId);
    if (!st.enabled) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isEn = AppLocale.isEnglish;
    final accent = webGeminiAccentColor(context);

    return Container(
      decoration: ShapeDecoration(
        color: accent.withValues(alpha: isDark ? 0.18 : 0.11),
        shape: StadiumBorder(side: BorderSide(color: accent.withValues(alpha: 0.36))),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(999)),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 13, color: accent),
                  const SizedBox(width: 4),
                  Text(
                    st.chipLabel(isEn),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: accent,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
          InkWell(
            borderRadius: const BorderRadius.horizontal(right: Radius.circular(999)),
            onTap: onDisable,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 5, 8, 5),
              child: Icon(Icons.close_rounded, size: 14, color: accent),
            ),
          ),
        ],
      ),
    );
  }
}

/// Embedded inside `_ModelSheet` when the user selects the 「Gemini 网页免费池」 tab.
class WebGeminiPoolPanel extends ConsumerWidget {
  const WebGeminiPoolPanel({
    super.key,
    required this.sessionId,
    required this.onConfirm,
  });

  final String? sessionId;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(webGeminiOutsourceProvider);
    final notifier = ref.read(webGeminiOutsourceProvider.notifier);
    final st = notifier.stateFor(sessionId);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isEn = AppLocale.isEnglish;
    final accent = webGeminiAccentColor(context);

    final connLabel = switch (st.browserConnected) {
      true => isEn ? 'BrowserOS neo connected' : 'BrowserOS neo 已连接',
      false => isEn ? 'BrowserOS neo offline' : 'BrowserOS neo 未连接',
      null => isEn ? 'Tap refresh to check BrowserOS neo' : '点击刷新检测 BrowserOS neo',
    };
    final connDot = switch (st.browserConnected) {
      true => const Color(0xFF10B981),
      false => const Color(0xFF9CA3AF),
      null => scheme.onSurfaceVariant.withValues(alpha: 0.45),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: connDot, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    connLabel,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
                SizedBox(
                  width: 28,
                  height: 28,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 17,
                    tooltip: isEn ? 'Refresh connection' : '刷新连接状态',
                    onPressed: st.probing ? null : () => unawaited(notifier.probe(sessionId)),
                    icon: st.probing
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.onSurfaceVariant),
                          )
                        : Icon(Icons.refresh_rounded, color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
          if (st.syncError != null && st.syncError!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded, size: 16, color: scheme.onErrorContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      st.syncError!,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          Text(
            isEn ? 'Web Gemini Model' : '网页模型',
            style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 2.35,
            children: [
              for (final m in WebGeminiModel.values)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => unawaited(notifier.updateConfig(sessionId: sessionId, enabled: true, model: m)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: st.model == m && st.enabled
                          ? accent.withValues(alpha: isDark ? 0.18 : 0.10)
                          : scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: st.model == m && st.enabled
                            ? accent.withValues(alpha: 0.55)
                            : scheme.outlineVariant.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          m.label(isEn),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: st.model == m && st.enabled ? accent : scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          m.desc(isEn),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (st.model != WebGeminiModel.auto) ...[
            const SizedBox(height: 14),
            Text(
              isEn ? 'Thinking Level' : '思考强度',
              style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            SegmentedPill<WebGeminiThinking>(
              height: 40,
              segments: [
                for (final t in WebGeminiThinking.values) PillSegment(t, t.label(isEn)),
              ],
              selected: st.thinking,
              onChanged: (t) => unawaited(notifier.updateConfig(sessionId: sessionId, enabled: true, thinking: t)),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              _CompactCheckTile(
                value: st.onceOnly,
                label: isEn ? 'This turn only' : '仅本次生效',
                accent: accent,
                onChanged: (v) => unawaited(notifier.updateConfig(sessionId: sessionId, onceOnly: v)),
              ),
              _CompactCheckTile(
                value: st.webSearch,
                label: isEn ? 'Web search' : '联网搜索',
                accent: accent,
                onChanged: (v) => unawaited(notifier.updateConfig(sessionId: sessionId, webSearch: v)),
              ),
              _CompactCheckTile(
                value: st.attachProject,
                label: isEn ? 'Attach project' : '附带本项目',
                accent: accent,
                onChanged: (v) => unawaited(notifier.updateConfig(sessionId: sessionId, attachProject: v)),
              ),
              _CompactCheckTile(
                value: st.keepHistory,
                label: isEn ? 'Keep history' : '保留网页记录',
                accent: accent,
                onChanged: (v) => unawaited(notifier.updateConfig(sessionId: sessionId, keepHistory: v)),
              ),
            ],
          ),
          if (st.syncError != null && st.syncError!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded, size: 16, color: scheme.onErrorContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      st.syncError!,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: accent, foregroundColor: Colors.white),
            onPressed: () async {
              final err = await notifier.updateConfig(sessionId: sessionId, enabled: true);
              if (err == null) onConfirm();
            },
            child: Text(
              isEn
                  ? 'Use ${st.chipLabel(true)} (0 AGY)'
                  : '使用 ${st.chipLabel(false)}（0 消耗 AGY）',
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactCheckTile extends StatelessWidget {
  const _CompactCheckTile({
    required this.value,
    required this.label,
    required this.accent,
    required this.onChanged,
  });

  final bool value;
  final String label;
  final Color accent;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: Checkbox(
                value: value,
                activeColor: accent,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (v) => onChanged(v ?? false),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface),
            ),
          ],
        ),
      ),
    );
  }
}
