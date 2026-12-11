import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/models_state.dart';
import '../../theme/theme.dart';

/// Parsed quota snapshot from model catalog provider group labels
/// (e.g. `★ 思考强度直选 (5h 93%(2h15m) · 周 70%(3d))`).
class QuotaSnapshot {
  const QuotaSnapshot({
    this.fiveHour,
    this.fiveHourReset,
    this.weekly,
    this.weeklyReset,
    required this.sourceLabel,
  });

  final int? fiveHour;
  final String? fiveHourReset;
  final int? weekly;
  final String? weeklyReset;
  final String sourceLabel;

  bool get hasAny => fiveHour != null || weekly != null;

  bool get isLow => (fiveHour != null && fiveHour! <= 20) || (weekly != null && weekly! <= 20);

  int get primaryPercent => fiveHour ?? weekly ?? 0;
}

final _fiveHourRe = RegExp(r'5h\s*(\d{1,3})\s*%(?:\s*\(([^)]+)\))?', caseSensitive: false);
final _weeklyRe = RegExp(r'(?:周|weekly|7d|w)\s*(\d{1,3})\s*%(?:\s*\(([^)]+)\))?', caseSensitive: false);

QuotaSnapshot? parseQuotaFromLabel(String label) {
  final fiveM = _fiveHourRe.firstMatch(label);
  final weekM = _weeklyRe.firstMatch(label);
  if (fiveM == null && weekM == null) return null;
  final five = fiveM == null ? null : int.tryParse(fiveM.group(1)!)?.clamp(0, 100);
  final fiveReset = fiveM?.group(2)?.trim();
  final week = weekM == null ? null : int.tryParse(weekM.group(1)!)?.clamp(0, 100);
  final weekReset = weekM?.group(2)?.trim();
  if (five == null && week == null) return null;
  return QuotaSnapshot(
    fiveHour: five,
    fiveHourReset: fiveReset != null && fiveReset.isNotEmpty ? fiveReset : null,
    weekly: week,
    weeklyReset: weekReset != null && weekReset.isNotEmpty ? weekReset : null,
    sourceLabel: label.trim(),
  );
}

final activeQuotaSnapshotProvider = Provider<QuotaSnapshot?>((ref) {
  final catalog = ref.watch(currentModelCatalogProvider);
  if (catalog == null) return null;
  for (final group in catalog.groups) {
    final parsed = parseQuotaFromLabel(group.name);
    if (parsed != null && parsed.hasAny) return parsed;
  }
  return null;
});

Color quotaToneColor(int percent, BuildContext context) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  // iPhone battery style: >50% green, 21%-50% yellow, <=20% red.
  if (percent > 50) return isDark ? const Color(0xFF30D158) : const Color(0xFF34C759);
  if (percent > 20) return isDark ? const Color(0xFFFFD60A) : const Color(0xFFF5A623);
  return isDark ? const Color(0xFFFF453A) : const Color(0xFFFF3B30);
}

/// Compact dual-ring quota meter placed beside [ContextRing] in the composer.
/// Outer ring = 5h remaining quota; inner ring = weekly remaining quota.
class QuotaRingBadge extends ConsumerWidget {
  const QuotaRingBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quota = ref.watch(activeQuotaSnapshotProvider);
    if (quota == null) return const SizedBox.shrink();

    final outerPct = quota.fiveHour ?? quota.weekly!;
    final innerPct = quota.fiveHour != null ? quota.weekly : null;
    final outerColor = quotaToneColor(outerPct, context);
    final innerColor = innerPct == null ? null : quotaToneColor(innerPct, context);
    final trackColor = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.14);
    final textStyle = AppType.tabular(
      Theme.of(context).textTheme.labelMedium!.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
    );

    return Tooltip(
      message: _tooltip(quota),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showDetailSheet(context, quota),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CustomPaint(
                  painter: _DualRingPainter(
                    outerFraction: outerPct / 100.0,
                    outerColor: outerColor,
                    innerFraction: innerPct == null ? null : innerPct / 100.0,
                    innerColor: innerColor,
                    trackColor: trackColor,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text('$outerPct%', style: textStyle),
            ],
          ),
        ),
      ),
    );
  }

  String _tooltip(QuotaSnapshot q) {
    final parts = <String>[
      if (q.fiveHour != null) '5h ${q.fiveHour}%',
      if (q.weekly != null) '${AppLocale.isEnglish ? 'Weekly' : '周'} ${q.weekly}%',
    ];
    return parts.join(' · ');
  }

  void _showDetailSheet(BuildContext context, QuotaSnapshot q) {
    final theme = Theme.of(context);
    final isEn = AppLocale.isEnglish;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isEn ? 'AI Remaining Quota' : '当前 AI 剩余额度',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                isEn
                    ? 'Outer ring = 5-hour window · Inner ring = weekly pool'
                    : '外环 = 5 小时短窗 · 内环 = 周总额度',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              if (q.fiveHour != null)
                _QuotaBarRow(
                  label: isEn ? '5-hour window' : '5 小时池余量',
                  resetText: q.fiveHourReset,
                  percent: q.fiveHour!,
                ),
              if (q.fiveHour != null && q.weekly != null) const SizedBox(height: 14),
              if (q.weekly != null)
                _QuotaBarRow(
                  label: isEn ? 'Weekly pool' : '周总额度余量',
                  resetText: q.weeklyReset,
                  percent: q.weekly!,
                ),
              if (q.isLow) ...[
                const SizedBox(height: 14),
                Text(
                  isEn
                      ? 'Quota is running low. Consider switching models or waiting for reset.'
                      : '余量偏低，建议切换备用模型或稍候回血。',
                  style: theme.textTheme.bodySmall?.copyWith(color: quotaToneColor(10, context)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _QuotaBarRow extends StatelessWidget {
  const _QuotaBarRow({required this.label, required this.percent, this.resetText});

  final String label;
  final int percent;
  final String? resetText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEn = AppLocale.isEnglish;
    final color = quotaToneColor(percent, context);
    final subtitle = resetText == null
        ? null
        : (isEn ? 'Resets in $resetText' : '$resetText 后重置');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                subtitle == null ? label : '$label · $subtitle',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$percent%',
              style: AppType.tabular(theme.textTheme.titleSmall!.copyWith(color: color, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: percent / 100.0,
            minHeight: 9,
            color: color,
            backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.12),
          ),
        ),
      ],
    );
  }
}

class _DualRingPainter extends CustomPainter {
  const _DualRingPainter({
    required this.outerFraction,
    required this.outerColor,
    required this.trackColor,
    this.innerFraction,
    this.innerColor,
  });

  final double outerFraction;
  final Color outerColor;
  final double? innerFraction;
  final Color? innerColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerStroke = innerFraction == null ? 2.4 : 2.2;
    final outerRadius = (math.min(size.width, size.height) - outerStroke) / 2;

    void drawRing(double radius, double strokeWidth, double fraction, Color color) {
      final trackPaint = Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;
      canvas.drawCircle(center, radius, trackPaint);

      final clamped = fraction.clamp(0.0, 1.0);
      if (clamped <= 0) return;
      final activePaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * clamped,
        false,
        activePaint,
      );
    }

    drawRing(outerRadius, outerStroke, outerFraction, outerColor);
    if (innerFraction != null && innerColor != null) {
      final innerRadius = outerRadius - outerStroke - 1.5;
      if (innerRadius > 2) {
        drawRing(innerRadius, 1.9, innerFraction!, innerColor!);
      }
    }
  }

  @override
  bool shouldRepaint(_DualRingPainter oldDelegate) =>
      oldDelegate.outerFraction != outerFraction ||
      oldDelegate.outerColor != outerColor ||
      oldDelegate.innerFraction != innerFraction ||
      oldDelegate.innerColor != innerColor ||
      oldDelegate.trackColor != trackColor;
}
