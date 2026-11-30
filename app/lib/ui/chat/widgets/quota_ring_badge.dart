import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/models_state.dart';
import '../../theme/theme.dart';

/// Parsed quota snapshot from model catalog provider group labels
/// (e.g. `★ 思考强度直选 (5h 93% · 周 70%)`).
class QuotaSnapshot {
  const QuotaSnapshot({this.fiveHour, this.weekly, required this.sourceLabel});

  final int? fiveHour;
  final int? weekly;
  final String sourceLabel;

  bool get hasAny => fiveHour != null || weekly != null;

  int get primaryPercent => fiveHour ?? weekly ?? 0;
}

final _fiveHourRe = RegExp(r'5h\s*(\d{1,3})\s*%', caseSensitive: false);
final _weeklyRe = RegExp(r'(?:周|weekly|7d|w)\s*(\d{1,3})\s*%', caseSensitive: false);

QuotaSnapshot? parseQuotaFromLabel(String label) {
  final fiveM = _fiveHourRe.firstMatch(label);
  final weekM = _weeklyRe.firstMatch(label);
  if (fiveM == null && weekM == null) return null;
  final five = fiveM == null ? null : int.tryParse(fiveM.group(1)!)?.clamp(0, 100);
  final week = weekM == null ? null : int.tryParse(weekM.group(1)!)?.clamp(0, 100);
  if (five == null && week == null) return null;
  return QuotaSnapshot(fiveHour: five, weekly: week, sourceLabel: label.trim());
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
  if (percent > 50) return isDark ? const Color(0xFF34D399) : const Color(0xFF059669);
  if (percent >= 20) return isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);
  return isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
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
    final scheme = theme.colorScheme;
    final isEn = AppLocale.isEnglish;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isEn ? 'Remaining Quota' : '当前实时剩余额度',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                q.sourceLabel,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              if (q.fiveHour != null)
                _QuotaBarRow(
                  label: isEn ? '5-hour window (outer ring)' : '5 小时池余量（外圈）',
                  percent: q.fiveHour!,
                ),
              if (q.fiveHour != null && q.weekly != null) const SizedBox(height: 12),
              if (q.weekly != null)
                _QuotaBarRow(
                  label: isEn ? 'Weekly pool (inner ring)' : '周总额度余量（内圈）',
                  percent: q.weekly!,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuotaBarRow extends StatelessWidget {
  const _QuotaBarRow({required this.label, required this.percent});

  final String label;
  final int percent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = quotaToneColor(percent, context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: theme.textTheme.bodyMedium),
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
            minHeight: 7,
            color: color,
            backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.1),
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
