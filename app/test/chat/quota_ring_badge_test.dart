import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/ui/chat/widgets/quota_ring_badge.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseQuotaFromLabel', () {
    test('parses dual 5h and weekly quota with Chinese countdowns', () {
      final snap = parseQuotaFromLabel('★ 思考强度直选 (5h 87%(1小时26分后重置) / 周 38%(1天16小时后重置))');
      expect(snap, isNotNull);
      expect(snap!.fiveHour, 87);
      expect(snap.fiveHourReset, '1小时26分后重置');
      expect(snap.weekly, 38);
      expect(snap.weeklyReset, '1天16小时后重置');
      expect(snap.isLow, isFalse);
      expect(snap.primaryPercent, 87);
    });

    test('parses English weekly label and flags low quota when <= 20%', () {
      final snap = parseQuotaFromLabel('Provider (5h 90%(2h) · weekly 15%(3d))');
      expect(snap, isNotNull);
      expect(snap!.fiveHour, 90);
      expect(snap.weekly, 15);
      expect(snap.weeklyReset, '3d');
      expect(snap.isLow, isTrue);
    });

    test('returns null for ordinary provider group names', () {
      expect(parseQuotaFromLabel('DeepSeek Official'), isNull);
      expect(parseQuotaFromLabel('Anthropic'), isNull);
    });
  });

  testWidgets('QuotaRingBadge renders dual ring and opens detail sheet on tap', (tester) async {
    const catalog = ModelCatalog(
      defaultSelection: null,
      routableProviders: ['effort-direct'],
      groups: [
        ProviderGroup(
          'effort-direct',
          '★ 思考强度直选 (5h 87%(1h26m) / 周 38%(1d16h))',
          [],
        ),
      ],
      failures: [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentModelCatalogProvider.overrideWithValue(catalog),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Center(child: QuotaRingBadge()),
          ),
        ),
      ),
    );

    expect(find.text('87%'), findsOneWidget);

    await tester.tap(find.byType(QuotaRingBadge));
    await tester.pumpAndSettle();

    expect(find.text('87%'), findsNWidgets(2));
    expect(find.text('38%'), findsOneWidget);
  });

  testWidgets('QuotaRingBadge hides cleanly when catalog carries no quota tag', (tester) async {
    const catalog = ModelCatalog(
      defaultSelection: null,
      routableProviders: ['deepseek'],
      groups: [
        ProviderGroup('deepseek', 'DeepSeek', []),
      ],
      failures: [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentModelCatalogProvider.overrideWithValue(catalog),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Center(child: QuotaRingBadge()),
          ),
        ),
      ),
    );

    expect(
      find.descendant(of: find.byType(QuotaRingBadge), matching: find.byType(CustomPaint)),
      findsNothing,
    );
    expect(
      find.descendant(of: find.byType(QuotaRingBadge), matching: find.byType(InkWell)),
      findsNothing,
    );
  });
}
