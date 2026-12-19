import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'codex.dart';

/// Only the offline test process is attached here. Never share the live client,
/// its authentication context, selected project or outstanding approvals.
class DiagnosticsDialog extends StatefulWidget {
  const DiagnosticsDialog({super.key});

  @override
  State<DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends State<DiagnosticsDialog> {
  static const _channel = MethodChannel('pad/check');
  static const _command = 'python3 -I -c "print(6 * 7)"';
  late final CodexClient _client;
  Timer? _timer;
  String? _turn;
  String? _failure;
  bool _ready = false;
  bool _approved = false;
  bool _invoked = false;
  bool _verified = false;
  bool _passed = false;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _client = CodexClient(sendLine: _send, runShell: _run);
    _channel.setMethodCallHandler(_receive);
    unawaited(_start());
  }

  void _deadline(int seconds, String message) {
    _timer?.cancel();
    _timer = Timer(Duration(seconds: seconds), () => _finish(message));
  }

  Future<void> _start() async {
    _deadline(65, '启动超时。请确认独立 Ubuntu 已安装并可用。');
    try {
      await _channel.invokeMethod('start');
      if (_closed) return;
      await _client.initialize();
      if (_closed) return;
      if (!_client.ready || _hasError) {
        return _finish('Codex CLI 初始化失败。请检查本地运行环境。');
      }
      setState(() => _ready = true);
      _deadline(45, '没有收到预期的本地工具请求。');
      await _client.send('验证本地命令执行，计算 6 × 7');
      if (!_closed && (_hasError || !_client.busy)) {
        _finish('未能启动本地自检任务。');
      }
    } on PlatformException catch (error) {
      _finish(error.message ?? '无法启动本地服务，请检查 Root 授权。');
    } catch (_) {
      _finish('无法连接自检服务。请检查独立 Ubuntu 和 Root 授权。');
    }
  }

  bool get _hasError => _client.messages.any((m) => m['role'] == 'error');

  Future<void> _send(String line) async {
    if (_closed) return;
    try {
      await _channel.invokeMethod('send', line);
    } catch (_) {
      _finish('发送失败，自检连接已中断。');
    }
  }

  Future<void> _receive(MethodCall call) async {
    if (_closed) return;
    if (call.method == 'lost') {
      _client.disconnected();
      return _finish('本地自检连接已断开，未确认结果。');
    }
    if (call.method != 'line' || call.arguments is! String) return;
    final line = call.arguments as String;
    try {
      final frame = jsonDecode(line) as Map<String, dynamic>;
      final method = frame['method'];
      final params = frame['params'];
      if (frame['id'] != null && method != null) {
        // Do not expose any other server approval (including native shell or
        // file changes) through the one-time test button.
        final args = params is Map ? params['arguments'] : null;
        if (_turn != null ||
            !_ready ||
            !_client.busy ||
            method != 'item/tool/call' ||
            params is! Map ||
            params['tool'] != 'codexpad_shell' ||
            params['threadId'] != _client.threadId ||
            _client.threadId == null ||
            params['turnId'] is! String ||
            (params['turnId'] as String).isEmpty ||
            args is! Map ||
            args.length != 1 ||
            args['command'] != _command) {
          return _finish('已拦截非预期请求，自检停止。');
        }
        _turn = params['turnId'] as String;
        _deadline(170, '等待批准超时，命令未执行。');
      }

      _client.receive(line);
      if (_closed) return;
      if (_hasError || method == 'error' || frame['error'] != null) {
        return _finish('Codex CLI 返回错误，自检未完成。');
      }
      if (method == 'item/tool/call') {
        if (_client.approval == null) {
          return _finish('未收到当前任务的命令审批。');
        }
        setState(() {});
      }
      if (method == 'turn/completed') {
        final turn = params['turn'];
        final success =
            _approved &&
            _invoked &&
            _verified &&
            _turn != null &&
            !_client.busy &&
            _client.ready &&
            params['threadId'] == _client.threadId &&
            turn['id'] == _turn &&
            turn['status'] == 'completed' &&
            _client.messages.any(
              (m) =>
                  m['role'] == 'assistant' &&
                  m['id'].toString().startsWith('$_turn:') &&
                  m['text'].toString().contains('自检通过'),
            );
        _finish(success ? null : '任务已结束，但 Python 结果或模拟回复未通过校验。');
      }
    } catch (_) {
      _finish('自检消息格式异常，已停止。');
    }
  }

  Future<void> _answer(bool allow) async {
    if (_closed || _approved || _turn == null || _client.approval == null)
      return;
    if (!allow) {
      await _client.answer(false);
      return _finish('已拒绝，未执行 Python 命令。');
    }
    setState(() => _approved = true);
    _deadline(60, '执行超时，未确认 Python 结果。');
    await _client.answer(true);
  }

  Future<String> _run(String cwd, String command) async {
    if (_closed ||
        !_approved ||
        _invoked ||
        command != _command ||
        cwd != '/workspace' ||
        !_client.busy ||
        !_client.ready) {
      _finish('已拦截未经确认或重复的命令。');
      throw StateError('未授权');
    }
    _invoked = true;
    try {
      // Deliberately no parameters. The native endpoint owns the constant.
      final value = await _channel.invokeMethod<String>('run');
      if (_closed) throw StateError('自检已关闭');
      if (value?.trim() != '42') {
        _finish('Python 未返回预期的 42。');
        throw StateError('结果不符');
      }
      setState(() => _verified = true);
      _deadline(45, 'Python 已返回 42，仍未收到完整的 CLI 回执。');
      return '42';
    } catch (_) {
      _finish('Python 执行失败，请检查本地运行环境。');
      rethrow;
    }
  }

  void _finish(String? failure) {
    if (_closed) return;
    setState(() {
      _failure = failure;
      _passed = failure == null;
    });
    _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _channel.setMethodCallHandler(null);
    _client.dispose();
    unawaited(_channel.invokeMethod<void>('close').catchError((Object _) {}));
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final pending = !_closed && !_approved && _client.approval != null;
    final done = _passed
        ? 3
        : _verified
        ? 2
        : _ready
        ? 1
        : 0;
    final stages = [
      '启动本地 Codex CLI',
      _verified
          ? 'Python 返回 42'
          : _approved
          ? '正在执行 Python'
          : pending
          ? '等待你批准下方命令'
          : '等待命令请求',
      '核对离线模拟回复',
    ];
    return AlertDialog(
      scrollable: true,
      title: Text(_passed ? '离线自检通过' : '离线自检'),
      content: SizedBox(
        width: 424,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '模型回复由本机模拟。Codex CLI 和 Python 真实运行，命令需你手动批准。'
              '无需登录，不连接外部服务，也不读取你的文件。',
              style: TextStyle(height: 1.55, color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            for (int i = 0; i < stages.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    if (i == done && !_closed && !pending)
                      const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        i < done
                            ? Icons.check_circle_rounded
                            : i == done && pending
                            ? Icons.pan_tool_outlined
                            : Icons.circle_outlined,
                        size: 18,
                        color: i < done || (i == done && pending)
                            ? colors.primary
                            : colors.outline,
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        stages[i],
                        style: TextStyle(
                          color: i > done ? colors.outline : colors.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const SelectableText(
                _command,
                style: TextStyle(fontFamily: 'monospace', fontSize: 14),
              ),
            ),
            if (_failure != null) ...[
              const SizedBox(height: 12),
              Text(_failure!, style: TextStyle(color: colors.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _close();
            Navigator.of(context).pop();
          },
          child: const Text('关闭'),
        ),
        if (pending) ...[
          TextButton(onPressed: () => _answer(false), child: const Text('拒绝')),
          FilledButton(
            onPressed: () => _answer(true),
            child: const Text('仅批准这一次'),
          ),
        ],
      ],
    );
  }
}
