import 'package:codex_pad/reply.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> showReply(
  WidgetTester tester,
  String text, {
  bool dark = false,
  double width = 370,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Scaffold(
        body: SizedBox(
          width: width,
          child: SingleChildScrollView(child: AgentReply(text: text)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

TextSpan spanOf(WidgetTester tester, String visible) =>
    tester
            .widgetList<Text>(find.byType(Text))
            .singleWhere((t) => t.textSpan?.toPlainText() == visible)
            .textSpan
        as TextSpan;

void main() {
  testWidgets('Chinese prose, heading, lists, inline code and passive links', (
    tester,
  ) async {
    await showReply(tester, '''## 结果
**运行** `pwd`，~~旧值~~
- 目录
  - [x] 测试
1. 下一步
> 注意
> [示例](https://example.invalid/)''');
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.text('结果', findRichText: true), findsOneWidget);
    expect(find.text('•'), findsOneWidget);
    expect(find.text('☑'), findsOneWidget);
    expect(find.text('1.'), findsOneWidget);
    final spans = spanOf(tester, '运行 pwd，旧值').children!;
    expect(spans.first.style?.fontWeight, FontWeight.w700);
    expect(spans[2].style?.fontFamily, 'monospace');
    expect(spans[4].style?.decoration, TextDecoration.lineThrough);
    final quote = spanOf(tester, '注意\n[示例](https://example.invalid/)');
    expect(
      quote.children!.whereType<TextSpan>().every((s) => s.recognizer == null),
      true,
    );
  });

  testWidgets(
    'unfinished fence renders while streaming, copy uses source only',
    (tester) async {
      String? copied;
      final channel = tester.binding.defaultBinaryMessenger;
      channel.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => channel.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      const snippet = '  print("中文")\n  # 保留缩进';
      await showReply(tester, '```python\n$snippet');
      expect(find.text('python'), findsOneWidget);
      expect(spanOf(tester, snippet).children!.first.style?.color, isNull);
      await showReply(tester, '```python\n$snippet\n```\n结束');
      expect(find.text('结束', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('复制代码'));
      await tester.pump();
      expect(copied, snippet);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('narrow panes wrap long snippets and use theme-aware tokens', (
    tester,
  ) async {
    final code = 'const name = "' + ('a' * 180) + '";';
    final markdown = '~~~dart\n$code\n~~~\n```diff\n+yes\n-no\n```';
    await showReply(tester, markdown, width: 170);
    final light = spanOf(tester, code).children!.first.style?.color;
    expect(light, isNotNull);
    expect(spanOf(tester, '+yes\n-no').children!.length, 2);
    await showReply(tester, markdown, width: 170, dark: true);
    final dark = spanOf(tester, code).children!.first.style?.color;
    expect(dark, isNot(light));
    expect(tester.takeException(), isNull);
  });

  testWidgets('four-backtick fence can include a triple-backtick line', (
    tester,
  ) async {
    await showReply(tester, '````text\n```\n**原文**\n````\n# 说明');
    expect(spanOf(tester, '```\n**原文**').toPlainText(), '```\n**原文**');
    expect(find.text('说明', findRichText: true), findsOneWidget);
  });
}
