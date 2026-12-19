import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:codex_pad/main.dart';

void main() {
  for (final size in [
    const Size(1292, 915),
    const Size(915, 1292),
    const Size(390, 760),
  ]) {
    testWidgets('shell layout $size', (t) async {
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(
        const MethodChannel('pad/runtime'),
        (call) async => call.method == 'load' ? '{}' : null,
      );
      addTearDown(() {
        m.setMockMethodCallHandler(const MethodChannel('pad/runtime'), null);
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
        t.view.resetViewInsets();
      });
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      await t.pumpWidget(const PadApp());
      await t.pumpAndSettle();
      expect(find.text('今天要做什么？'), findsOneWidget);
      if (size.width >= 940) expect(find.text('Codex Pad'), findsOneWidget);
      await t.tap(find.byIcon(Icons.tune));
      await t.pumpAndSettle();
      expect(find.text('执行权限'), findsOneWidget);
      await t.tap(find.byIcon(Icons.close).last);
      await t.pumpAndSettle();
      if (size.width >= 680) {
        await t.tap(find.byIcon(Icons.terminal));
        await t.pumpAndSettle();
        expect(find.text('连接独立 Ubuntu 后使用工作区。'), findsOneWidget);
        await t.tap(find.byIcon(Icons.close).last);
        await t.pumpAndSettle();
      }
      await t.enterText(find.byType(TextField).first, '测试');
      t.view.viewInsets = const FakeViewPadding(bottom: 350);
      await t.pumpAndSettle();
      expect(find.text('测试'), findsOneWidget);
    });
  }
}
