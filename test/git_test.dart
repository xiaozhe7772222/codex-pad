import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:codex_pad/git.dart';
import 'package:codex_pad/workspace_service.dart';

class Repo extends WorkspaceService {
  Repo() : super('/workspace/Lab');
  String status = '??';
  bool stale = false;
  Map? commit;
  Map? diff;
  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> q) async {
    switch (q['op']) {
      case 'status':
        return {
          'branch': 'main',
          'head': 'abcd',
          'revision': 'checked-index',
          'entries': [
            if (status.isNotEmpty) [status, 'hello.py'],
          ],
          'history': [
            ['abcd', 'A', '2026-10-02', 'first'],
          ],
        };
      case 'diff':
        diff = q;
        return {'diff': '@@ -0,0 +1 @@\n+print(42)'};
      case 'stage':
        status = 'A ';
        return {'ok': true};
      case 'unstage':
        status = '??';
        return {'ok': true};
      case 'commit':
        if (stale) throw const WorkspaceException('暂存区已变化');
        commit = q;
        status = '';
        return {'summary': '提交成功'};
      default:
        throw StateError('Unexpected request');
    }
  }
}

void main() {
  test('parse two column status', () {
    final both = Change.from(['MM', 'test']);
    expect(both.work && both.index, isTrue);
    expect(Change.from(['UU', 'test']).conflict, isTrue);
    expect(Change.from(['??', 'test']).index, isFalse);
  });
  for (final stale in [true, false]) {
    testWidgets('Git change review, explicit commit, stale=$stale', (t) async {
      final repo = Repo();
      String opened = '', quoted = '';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: GitPane(
                service: repo,
                onOpen: (s) => opened = s,
                onQuote: (s) => quoted = s,
                dirty: 1,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.byTooltip('打开 hello.py'));
      expect(opened, 'hello.py');
      await tap(find.text('hello.py'));
      expect(repo.diff?['untracked'], true);
      expect(find.text('+print(42)'), findsOneWidget);
      await tap(find.byTooltip('引用到对话'));
      expect(quoted, contains('+print(42)'));
      await tap(find.byTooltip('暂存'));
      await tap(find.byTooltip('取消暂存 hello.py'));
      await tap(find.byTooltip('暂存 hello.py'));
      await tap(find.text('hello.py'));
      expect(repo.diff?['staged'], true);
      await tap(find.byTooltip('返回 Git'));
      await tap(find.textContaining('提交已暂存更改'));
      await tap(find.text('取消'));
      expect(repo.commit, isNull);
      await tap(find.textContaining('提交已暂存更改'));
      final input = find.byType(TextFormField);
      await t.enterText(input.at(0), 'Tester');
      await t.enterText(input.at(1), 'test@local.invalid');
      await t.enterText(input.at(2), '新增示例');
      await t.pumpAndSettle();
      repo.stale = stale;
      await t.ensureVisible(find.text('确认本地提交'));
      await tap(find.text('确认本地提交'));
      if (stale) {
        expect(repo.commit, isNull);
        expect(find.text('暂存区已变化'), findsOneWidget);
        await tap(find.byTooltip('刷新 Git'));
      } else {
        expect(repo.commit?['revision'], 'checked-index');
        expect(repo.commit?['message'], '新增示例');
        expect(find.text('工作区干净'), findsOneWidget);
      }
      await tap(find.byTooltip('提交历史'));
      await tap(find.text('first'));
      expect(repo.diff?['revision'], 'abcd');
    });
  }
}
