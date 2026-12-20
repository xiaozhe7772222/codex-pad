import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:codex_pad/workbench.dart';
import 'package:codex_pad/editor.dart';

const bus = MethodChannel('pad/runtime');
void main() {
  test('executable suffixes and path quoting', () {
    expect(runCommandFor("源 码/it's.py"), "python3 -- './源 码/it'\\''s.py'");
    expect(
      runCommandFor(r'$(echo cooked).js'),
      r"node -- './$(echo cooked).js'",
    );
    for (final invalid in [
      '../escape.py',
      '/tmp/out.py',
      'a\ncmd.py',
      'a.cc',
      'a.py.bak',
    ]) {
      expect(runCommandFor(invalid), isNull);
    }
    expect(languageFor('x.kt'), 'kotlin');
  });
  test('preserves tabs, whitespace, trailing newline and folded content', () {
    const sample = 'void hello(){\n\tprint(42);  \n}\n';
    final f = CodeBuffer([], 'a.dart', '', sample, false, false);
    expect(f.editor.text, sample);
    f.editor.collapseChunk(0, 2);
    expect(f.editor.text, sample);
    f.go(2, 3);
    expect(f.editor.selection.extentIndex, 1);
    expect(f.editor.selection.extentOffset, 3);
    f.dispose();
  });
  for (final width in [330.0, 850.0]) {
    testWidgets(
      'tabs, search, save revision, stale content and launch at $width',
      (t) async {
        final key = GlobalKey<WorkbenchState>();
        final files = {
          'a.py': '# A\r\nprint(1)\r\n',
          'b.js': '// B\n// 中文🙂 a\n',
        };
        final revisions = {'a.py': 1, 'b.js': 1};
        String? ran;
        final m = t.binding.defaultBinaryMessenger;
        m.setMockMethodCallHandler(bus, (call) async {
          if (call.method != 'workspace') return null;
          final q = jsonDecode(call.arguments['json']);
          final name = q['file'];
          Map doc() => {
            'sig': revisions[name].toString(),
            'body': base64Encode([
              if (name == 'a.py') ...[239, 187, 191],
              ...utf8.encode(files[name]!),
            ]),
          };
          switch (q['op']) {
            case 'list':
              return jsonEncode({
                'entries': [
                  for (final file in files.keys) [file, 'f', 32],
                ],
                'pos': 0,
                'total': 2,
              });
            case 'check':
            case 'read':
              return jsonEncode(doc());
            case 'write':
              if (q['sig'] != revisions[name].toString())
                return jsonEncode({'error': '磁盘版本已变更'});
              final bytes = base64Decode(q['body']);
              if (name == 'a.py') expect(bytes.take(3), [239, 187, 191]);
              files[name] = utf8.decode(bytes);
              revisions[name] = revisions[name]! + 1;
              return jsonEncode(doc());
            case 'search':
              return jsonEncode({
                'matches': [
                  ['b.js', 2, '// 中文🙂 a', 8],
                ],
                'more': false,
              });
            default:
              throw 'unexpected request';
          }
        });
        addTearDown(() {
          m.setMockMethodCallHandler(bus, null);
          t.view.resetPhysicalSize();
          t.view.resetDevicePixelRatio();
        });
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, 720);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Workbench(
                key: key,
                mode: 'files',
                cwd: '/workspace/p',
                onRun: (dir, c, title) async {
                  ran = c;
                },
                onQuote: (_) {},
                onPanel: (_) {},
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('a.py'));
        await t.pumpAndSettle();
        CodeBuffer current() =>
            t.widget<SourceEditor>(find.byType(SourceEditor)).buffer;
        final a = current();
        expect(a.editor.text, '# A\nprint(1)\n');
        a.editor.replaceSelection('# Hello\n');
        await t.pump(const Duration(milliseconds: 500));
        expect(key.currentState!.dirtyCount, 1);
        await t.tap(find.byTooltip('文件列表'));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('项目搜索  Ctrl+Shift+F'));
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField).first, 'a');
        await t.tap(find.byTooltip('搜索'));
        await t.pumpAndSettle();
        await t.tap(find.textContaining('2 行').last);
        await t.pumpAndSettle();
        expect(current().name, 'b.js');
        expect(current().editor.selection.extentIndex, 1);
        expect(current().editor.selection.extentOffset, 8);
        await t.tap(find.text('a.py').first);
        await t.pumpAndSettle();
        expect(current(), same(a));
        await t.tap(find.byTooltip('保存  Ctrl+S'));
        await t.pumpAndSettle();
        expect(files['a.py'], '# Hello\r\n# A\r\nprint(1)\r\n');
        await t.tap(find.byTooltip('运行文件'));
        await t.pumpAndSettle();
        await t.tap(find.text('运行一次'));
        await t.pumpAndSettle();
        expect(ran, "python3 -- './a.py'");
        a.editor.replaceSelection('X');
        revisions['a.py'] = 9;
        await t.pump();
        await t.tap(find.byTooltip('保存  Ctrl+S'));
        await t.pumpAndSettle();
        expect(find.text('磁盘版本已变更'), findsOneWidget);
        expect(a.changed, isTrue);
        await t.tap(find.byTooltip('关闭 a.py'));
        await t.pumpAndSettle();
        expect(find.text('放弃未保存的更改？'), findsOneWidget);
        await t.tap(find.text('取消'));
        await t.pumpAndSettle();
        expect(current(), same(a));
        await t.tap(find.byTooltip('查找  Ctrl+F'));
        await t.pump();
        expect(find.byTooltip('结束查找'), findsOneWidget);
        await t.tap(find.byTooltip('显示替换'));
        await t.pump();
        expect(find.byTooltip('全部替换'), findsOneWidget);
        await t.tap(find.byTooltip('结束查找'));
        await t.pump();
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(milliseconds: 550));
      },
    );
  }
}
