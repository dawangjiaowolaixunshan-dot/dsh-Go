import 'package:dsh_app/ui/chat/widgets/web_gemini_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('serializes free model+thinking command and parses reply tag cleanly', () {
    const st = WebGeminiOutsourceState(
      enabled: true,
      model: WebGeminiModel.carbon,
      thinking: WebGeminiThinking.high,
      webSearch: true,
      attachProject: true,
      onceOnly: true,
      keepHistory: false,
    );
    expect(st.toCommandLine(), '/web-gemini on model=carbon thinking=high search=1 proj=1 once=1 keep=0');
    expect(st.chipLabel(false), '网页免费 · Carbon · 高 · 联网 · 带项目');

    final parsed = parseWebGeminiReply(
      '### 双池切换状态\n<!-- [wg:v=6;enabled=1;model=carbon;thinking=low;search=0;once=0;keep=1;proj=1;conn=1] -->',
    );
    expect(parsed.hasTag, isTrue);
    expect(parsed.protocolVersion, 6);
    expect(parsed.enabled, isTrue);
    expect(parsed.model, WebGeminiModel.carbon);
    expect(parsed.thinking, WebGeminiThinking.low);
    expect(parsed.webSearch, isFalse);
    expect(parsed.attachProject, isTrue);
    expect(parsed.onceOnly, isFalse);
    expect(parsed.keepHistory, isTrue);
    expect(parsed.browserConnected, isTrue);
  });

  testWidgets('WebGeminiPoolPanel allows free model & thinking picking and resets after onceOnly send', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    var confirmed = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: WebGeminiPoolPanel(
                sessionId: null,
                onConfirm: () => confirmed = true,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('4 Carbon'), findsOneWidget);
    expect(find.text('4 Neon'), findsOneWidget);
    expect(find.text('思考强度'), findsOneWidget);

    await tester.tap(find.text('4 Carbon'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('高'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('联网搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('附带本项目'));
    await tester.pumpAndSettle();

    final st = container.read(webGeminiOutsourceProvider.notifier).stateFor(null);
    expect(st.enabled, isTrue);
    expect(st.model, WebGeminiModel.carbon);
    expect(st.thinking, WebGeminiThinking.high);
    expect(st.webSearch, isTrue);
    expect(st.attachProject, isTrue);
    expect(st.onceOnly, isTrue);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);

    container.read(webGeminiOutsourceProvider.notifier).consumeAfterSend(kWebGeminiPendingKey);
    final reset = container.read(webGeminiOutsourceProvider.notifier).stateFor(null);
    expect(reset.enabled, isFalse);
    expect(reset.model, WebGeminiModel.carbon);
    expect(reset.thinking, WebGeminiThinking.high);
    expect(reset.attachProject, isTrue);
  });
}
