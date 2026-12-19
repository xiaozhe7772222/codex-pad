import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  testWidgets('PTY emulation renders CSI, CJK and real multiline editor', (
    t,
  ) async {
    final term = Terminal();
    final doc = CodeLineEditingController.fromText('def f():\n    return 42');
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(child: TerminalView(term)),
              Expanded(child: CodeEditor(controller: doc)),
            ],
          ),
        ),
      ),
    );
    term.write('\x1b[32m平板\x1b[0m\r\n42');
    await t.pump();
    expect(term.buffer.getText(), contains('平板'));
    expect(term.buffer.getText(), contains('42'));
    expect(doc.text, contains('return 42'));
    await t.pumpWidget(const SizedBox());
    doc.dispose();
    await t.pump(const Duration(milliseconds: 200));
  });
}
