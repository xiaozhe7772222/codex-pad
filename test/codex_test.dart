import 'dart:convert';

import 'package:codex_pad/codex.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Json = Map<String, dynamic>;

/// Scripted JSON-lines peer. Replies may be deferred to exercise ordering races.
/// These tests never start an agent, open a web page or use real credentials.
class Peer {
  late final CodexClient client;
  final frames = <Json>[];
  final hold = <String>{};
  final responses = <String, Json>{
    'account/read': {'account': null, 'requiresOpenaiAuth': true},
    'model/list': {
      'data': [
        {'model': 'test-model'},
        {'id': 'test-model'},
        {'model': 'private', 'hidden': true},
      ],
    },
    'thread/list': {
      'data': [
        {'id': 'history', 'preview': '上次会话\n正文', 'cwd': '/workspace'},
      ],
    },
    'thread/start': {
      'thread': {'id': 'chat', 'cwd': '/workspace'},
    },
    'thread/resume': {
      'thread': {'id': 'chat', 'turns': []},
    },
    'turn/start': {
      'turn': {'id': 'turn', 'status': 'inProgress'},
    },
    'account/login/start': {
      'type': 'chatgptDeviceCode',
      'loginId': 'ticket',
      'verificationUrl': 'https://example.invalid/',
      'userCode': 'TEST',
    },
  };

  Peer({
    LocalTool? web,
    LocalTool? preview,
    LocalTool? device,
    Future<String> Function(String, String)? shell,
  }) {
    client = CodexClient(
      sendLine: write,
      browserTool: web,
      previewTool: preview,
      deviceTool: device,
      runShell: shell,
    );
    addTearDown(client.dispose);
  }

  Future<void> write(String line) async {
    final Json frame = jsonDecode(line);
    frames.add(frame);
    final String? method = frame['method'];
    if (method != null && frame.containsKey('id') && !hold.contains(method)) {
      reply(frame, responses[method] ?? {});
    }
  }

  void reply(Json request, Json result) =>
      client.receive(jsonEncode({'id': request['id'], 'result': result}));

  void emit(String method, Json params, {Object? id}) => client.receive(
    jsonEncode({
      'method': method,
      if (id != null) 'id': id,
      'params': {'threadId': 'chat', 'turnId': 'turn', ...params},
    }),
  );

  Json params(String method) =>
      frames.singleWhere((f) => f['method'] == method)['params'];
  Json result(Object id) => frames.singleWhere(
    (f) => f['id'] == id && f.containsKey('result'),
  )['result'];

  Future<void> start() async {
    await client.initialize();
    await client.send('开始');
    expect(client.busy, isTrue);
  }
}

void main() {
  test(
    'Android broker refuses native elevation and accepts no ambient access',
    () async {
      final p = Peer(shell: (d, c) async => 'never');
      await p.start();
      p.emit('item/commandExecution/requestApproval', {
        'command': 'pwd',
      }, id: 'cmd');
      p.emit('item/permissions/requestApproval', {
        'permissions': {
          'network': {'enabled': true},
        },
      }, id: 'net');
      await Future<void>.delayed(Duration.zero);
      expect(p.client.approval, isNull);
      expect(p.result('cmd')['decision'], 'decline');
      expect(p.result('net')['permissions'], isEmpty);
    },
  );
  test(
    'API login clears identity on logout and never emits the key to chat',
    () async {
      final p = Peer();
      await p.client.initialize();
      p.responses['account/login/start'] = {'type': 'apiKey'};
      p.responses['account/read'] = {
        'account': {'type': 'apiKey'},
      };
      await p.client.loginKey('mock-not-a-real-key');
      expect(p.client.account, 'API Key');
      expect(
        jsonEncode(p.client.messages),
        isNot(contains('mock-not-a-real-key')),
      );
      p.responses['account/read'] = {
        'account': null,
        'requiresOpenaiAuth': true,
      };
      await p.client.logout();
      expect(p.client.account, '未登录');
      expect(
        p.frames.singleWhere((v) => v['method'] == 'account/logout')['params'],
        isNull,
      );
    },
  );

  test(
    'custom Chat keeps real model label and uses flat tools for all CLI turns',
    () async {
      final p = Peer(
        preview: (a, b) async => 'ok',
        shell: (d, c) async => 'ok',
      );
      final c = p.client;
      c.model = 'gpt-6.3-astra';
      c.chatAdapter = true;
      await p.start();
      expect(c.model, 'gpt-6.3-astra');
      expect(p.params('thread/start')['model'], 'codexpad-chat');
      expect(p.params('turn/start')['model'], 'codexpad-chat');
      final tools = p.params('thread/start')['dynamicTools'] as List;
      expect(
        tools.map((v) => v['name']),
        containsAll(['codexpad_shell', 'codexpad_preview']),
      );
      final other = Peer();
      other.client.chatAdapter = true;
      await other.client.initialize();
      await other.client.resume('chat');
      expect(other.params('thread/resume')['model'], 'codexpad-chat');
      final official = Peer();
      official.client.model = 'gpt-6.3-astra';
      await official.start();
      expect(official.params('turn/start')['model'], 'gpt-6.3-astra');
    },
  );
  test('preview is scoped to the current task, duplicate deliveries execute once, no arbitrary target', () async {
    final actions = <String>[];
    final p = Peer(
      preview: (a, b) async {
        actions.add(a);
        return 'loaded';
      },
    );
    await p.start();
    const req = {
      'callId': 'preview-1',
      'tool': 'codexpad_preview',
      'arguments': {'action': 'open'},
    };
    p.emit('item/tool/call', req, id: 'ok');
    p.emit('item/tool/call', req, id: 'retry');
    p.emit('item/tool/call', {
      ...req,
      'callId': 'preview-2',
      'threadId': 'other',
    }, id: 'stale');
    p.emit('item/tool/call', {
      ...req,
      'callId': 'preview-3',
      'arguments': {'action': 'open', 'url': 'https://example.com'},
    }, id: 'url');
    p.emit('item/tool/call', {
      ...req,
      'callId': 'preview-4',
      'arguments': {'action': 'click'},
    }, id: 'click');
    p.emit('item/tool/call', {
      ...req,
      'callId': 'preview-5',
      'arguments': {'action': 'check'},
    }, id: 'check');
    await Future<void>.delayed(Duration.zero);
    expect(actions, ['open', 'check']);
    expect(p.result('ok')['success'], true);
    expect(p.result('retry'), p.result('ok'));
    for (final id in ['stale', 'url', 'click']) {
      expect(p.result(id)['success'], false);
    }
    expect(p.result('check')['success'], true);
  });
  const bash = {
    'callId': 'sh1',
    'tool': 'codexpad_shell',
    'arguments': {'command': 'python3 -V'},
  };
  test('shell requires human approval and duplicates run once', () async {
    var n = 0;
    final p = Peer(
      shell: (d, c) async {
        expect(d, '/workspace');
        expect(c, 'python3 -V');
        n++;
        return '3.14';
      },
    );
    await p.start();
    expect(p.params('thread/start')['sandbox'], 'read-only');
    p.emit('item/tool/call', bash, id: 'a');
    p.emit('item/tool/call', bash, id: 'b');
    expect(n, 0);
    expect(p.client.approval, contains('python3 -V'));
    await p.client.answer(true);
    await Future<void>.delayed(Duration.zero);
    expect(n, 1);
    expect(p.result('a')['success'], true);
    expect(p.result('b'), p.result('a'));
  });
  test('reject or interrupt a pending command without executing', () async {
    var n = 0;
    final p = Peer(
      shell: (d, c) async {
        n++;
        return '';
      },
    );
    await p.start();
    p.emit('item/tool/call', bash, id: 'denied');
    await p.client.answer(false);
    p.emit('item/tool/call', {...bash, 'callId': 'other'}, id: 'stop');
    await p.client.stop();
    await Future<void>.delayed(Duration.zero);
    expect(p.client.approval, isNull);
    expect(p.result('denied')['success'], false);
    expect(p.result('stop')['success'], false);
    expect(n, 0);
  });

  test(
    'initialize once, negotiate human approval and list visible models',
    () async {
      final p = Peer();
      final c = p.client;
      await Future.wait([c.initialize(), c.initialize()]);
      expect(c.ready, isTrue);
      expect(p.frames.map((f) => f['method']), [
        'initialize',
        'initialized',
        'account/read',
        'model/list',
        'thread/list',
      ]);
      expect(
        p.params('initialize')['capabilities']['requiredHumanApproval'],
        true,
      );
      expect(c.models, ['test-model']);
      expect(c.threads.single['title'], '上次会话');
      expect(c.account, '未登录');
      c.receive('unstructured stdio');
      c.receive('{"id":-42,"result":{}}');
      expect(c.messages, isEmpty);
    },
  );

  test('start inside workspace with explicit user approval and steer the same turn', () async {
    final p = Peer();
    final c = p.client;
    c.cwd = '/workspace/项目';
    c.model = 'test-model';
    c.effort = 'medium';
    await p.start();
    final thread = p.params('thread/start');
    expect(thread['cwd'], c.cwd);
    expect(thread['sandbox'], 'workspace-write');
    expect(thread['approvalPolicy'], 'on-request');
    expect(thread['approvalsReviewer'], 'user');
    expect(thread, isNot(contains('dynamicTools')));
    final turn = p.params('turn/start');
    expect(turn, isNot(contains('sandboxPolicy')));
    expect(turn['model'], c.model);
    expect(turn['effort'], c.effort);
    expect(turn['input'].single['text'], '开始');
    await c.send('加上回归测试');
    expect(p.params('turn/steer')['expectedTurnId'], 'turn');
    expect(p.params('turn/steer')['threadId'], 'chat');
  });

  test(
    'coalesce partial messages, deduplicate echoes and ignore late data',
    () async {
      final p = Peer();
      final c = p.client;
      await p.start();
      p.emit('item/started', {
        'item': {
          'id': 'u',
          'type': 'userMessage',
          'clientId': p.params('turn/start')['clientUserMessageId'],
          'content': [
            {'type': 'text', 'text': '开始'},
          ],
        },
      });
      const method = 'item/agentMessage/delta';
      p.emit(method, {'itemId': 'answer', 'delta': '已'});
      p.emit(method, {'itemId': 'answer', 'delta': '完成'});
      p.emit(method, {'threadId': 'other', 'itemId': 'answer', 'delta': 'x'});
      expect(c.messages.map((m) => m['text']), ['开始', '已完成']);
      p.emit('turn/diff/updated', {'diff': '+new'});
      expect(c.diff, '+new');
      p.emit('turn/completed', {
        'turn': {
          'id': 'turn',
          'status': 'completed',
          'items': [
            {'id': 'answer', 'type': 'agentMessage', 'text': '已完成。'},
          ],
        },
      });
      p.emit(method, {'itemId': 'answer', 'delta': 'late'});
      expect(c.busy, isFalse);
      expect(c.messages.map((m) => m['text']), ['开始', '已完成。']);
      await Future<void>.delayed(Duration.zero);
    },
  );

  test(
    'command output and exit status remain attached to one tool row',
    () async {
      final p = Peer();
      await p.start();
      final command = {
        'id': 'cmd',
        'type': 'commandExecution',
        'command': 'pwd',
      };
      p.emit('item/started', {
        'item': {...command, 'status': 'inProgress'},
      });
      p.emit('item/commandExecution/outputDelta', {
        'itemId': 'cmd',
        'delta': '/workspace\n',
      });
      p.emit('item/completed', {
        'item': {...command, 'status': 'completed', 'exitCode': 0},
      });
      final row = p.client.messages.singleWhere((m) => m['role'] == 'tool');
      expect(row['text'], contains('exit 0'));
      expect(row['text'], contains('/workspace'));
    },
  );

  test(
    'queue approvals, grant once, refuse stale or persistent permissions',
    () async {
      final p = Peer();
      final c = p.client;
      await p.start();
      const request = 'item/commandExecution/requestApproval';
      p.emit(request, {'command': 'pwd'}, id: 'cmd');
      p.emit('item/fileChange/requestApproval', {
        'reason': 'write README',
      }, id: 70);
      expect(c.approval, contains('pwd'));
      expect(p.frames.any((f) => f.containsKey('result')), isFalse);
      await c.answer(true);
      expect(p.result('cmd'), {'decision': 'accept'});
      expect(c.approval, contains('write README'));
      await c.answer(false);
      expect(p.result(70), {'decision': 'decline'});
      p.emit(request, {'threadId': 'other'}, id: 71);
      p.emit(request, {'turnId': 'old'}, id: 72);
      p.emit(request, {
        'availableDecisions': ['acceptForSession', 'cancel'],
      }, id: 73);
      expect(c.approval, isNull);
      expect(p.result(71)['decision'], 'decline');
      expect(p.result(72)['decision'], 'decline');
      expect(p.result(73)['decision'], 'cancel');
    },
  );

  test(
    'permission grants never exceed turn and remote resolutions clear UI',
    () async {
      final p = Peer();
      await p.start();
      const request = 'item/permissions/requestApproval';
      const access = {
        'network': {'enabled': true},
        'fileSystem': null,
      };
      p.emit(request, {'permissions': access}, id: 80);
      await p.client.answer(true);
      expect(p.result(80), {
        'scope': 'turn',
        'permissions': {
          'network': {'enabled': true},
        },
      });
      p.emit(request, {'permissions': access}, id: 81);
      await p.client.answer(false);
      expect(p.result(81), {'scope': 'turn', 'permissions': {}});
      p.emit(request, {'permissions': access}, id: 82);
      p.emit('serverRequest/resolved', {'requestId': 82});
      expect(p.client.approval, isNull);
      await p.client.answer(true);
      expect(p.frames.where((f) => f['id'] == 82), isEmpty);
    },
  );

  test('dynamic tools execute once per call, reject foreign threads and relay failure', () async {
    final actions = <String>[];
    final p = Peer(
      web: (action, args) async {
        actions.add(action);
        return 'ok';
      },
      device: (action, args) async {
        actions.add(action);
        throw StateError('denied');
      },
    );
    await p.start();
    final List tools = p.params('thread/start')['dynamicTools'];
    expect(tools.map((t) => t['name']), [
      'codexpad_browser',
      'codexpad_android',
    ]);
    const call = 'item/tool/call';
    const args = {
      'callId': 'once',
      'tool': 'codexpad_browser',
      'arguments': {'action': 'snapshot'},
    };
    p.emit(call, args, id: 'one');
    p.emit(call, args, id: 'two');
    p.emit(call, {...args, 'threadId': 'other'}, id: 'foreign');
    p.emit(call, {
      'callId': 'read',
      'tool': 'codexpad_android',
      'arguments': {'action': 'observe'},
    }, id: 'error');
    await Future<void>.delayed(Duration.zero);
    expect(actions, ['snapshot', 'observe']);
    expect(p.result('one')['success'], true);
    expect(p.result('one'), p.result('two'));
    expect(p.result('foreign')['success'], false);
    expect(p.result('error')['success'], false);
  });

  test(
    'stop during thread creation never submits the pending prompt',
    () async {
      final p = Peer();
      await p.client.initialize();
      p.hold.add('thread/start');
      final send = p.client.send('停下');
      await p.client.stop();
      p.reply(p.frames.last, p.responses['thread/start']!);
      await send;
      expect(p.client.busy, false);
      expect(p.frames.where((f) => f['method'] == 'turn/start'), isEmpty);
    },
  );

  test(
    'stop during turn startup uses returned ID and waits for completion',
    () async {
      final p = Peer();
      await p.client.initialize();
      p.hold.add('turn/start');
      final send = p.client.send('run');
      await Future<void>.delayed(Duration.zero);
      await p.client.stop();
      p.reply(p.frames.last, p.responses['turn/start']!);
      await send;
      expect(p.params('turn/interrupt'), {
        'threadId': 'chat',
        'turnId': 'turn',
      });
      expect(p.client.busy, true);
      p.emit('turn/completed', {
        'turn': {'id': 'turn', 'status': 'interrupted'},
      });
      expect(p.client.busy, false);
      await Future<void>.delayed(Duration.zero);
    },
  );

  test(
    'after disconnect resume history without replaying uncertain writes',
    () async {
      final p = Peer();
      final c = p.client;
      await c.initialize();
      p.hold.add('turn/start');
      final send = c.send('run once');
      await Future<void>.delayed(Duration.zero);
      final pending = p.frames.last;
      c.disconnected();
      await send;
      expect(c.busy, false);
      expect(c.ready, false);
      p.responses['thread/resume'] = {
        'thread': {
          'id': 'chat',
          'cwd': '/workspace/history',
          'turns': [
            {
              'id': 'past',
              'status': 'completed',
              'items': [
                {'id': 'saved', 'type': 'agentMessage', 'text': '已保存'},
              ],
            },
          ],
        },
      };
      await c.initialize();
      p.reply(pending, p.responses['turn/start']!);
      expect(p.params('thread/resume')['threadId'], 'chat');
      expect(p.frames.where((f) => f['method'] == 'turn/start'), hasLength(1));
      expect(c.cwd, '/workspace/history');
      expect(c.messages.single['text'], '已保存');
      expect(c.busy, false);
    },
  );

  test(
    'device login accepts HTTPS only and clears its code on disconnect',
    () async {
      final p = Peer();
      final c = p.client;
      await c.initialize();
      await c.login();
      expect(c.loginCode, 'TEST');
      p.emit('account/login/completed', {'loginId': 'other', 'success': true});
      expect(c.loginCode, 'TEST');
      c.disconnected();
      expect(c.loginCode, isNull);
      expect(c.loginUrl, isNull);
      await c.initialize();
      p.responses['account/login/start']!['verificationUrl'] =
          'http://example.invalid/';
      await c.login();
      expect(c.loginCode, isNull);
      expect(c.loginUrl, isNull);
      expect(c.messages.last['role'], 'error');
    },
  );
}
