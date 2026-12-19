import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

const _pty = MethodChannel('pad/pty');

/// One PTY supervisor per tab. Keeping a terminal independent of its viewport
/// preserves scrollback, foreground jobs and the shell when changing panels.
class ShellTabs extends ChangeNotifier {
  ShellTabs() {
    _pty.setMethodCallHandler((call) async {
      if (call.method == 'data') {
        final packet = call.arguments as Map;
        final tab = _tabs[packet['id']];
        if (tab != null && !tab.exited) tab.add(packet['data'] as Uint8List);
      } else if (call.method == 'exit') {
        _tabs[call.arguments]?.finish();
      }
    });
  }
  static int _next = 0;
  final _tabs = <int, ShellTab>{};
  final _selection = <String, int>{};
  bool _disposed = false;
  int get live => _tabs.values.where((t) => !t.exited).length;
  List<ShellTab> forProject(String cwd) =>
      _tabs.values.where((t) => t.cwd == cwd).toList();
  ShellTab? current(String cwd) =>
      _tabs[_selection[cwd]] ?? forProject(cwd).lastOrNull;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void select(ShellTab tab) {
    _selection[tab.cwd] = tab.id;
    _changed();
  }

  Future<ShellTab> create(String cwd, {String? command, String? title}) async {
    if (live >= 8) throw StateError('已有 8 个运行中的终端，请先关闭一个。');
    if (_disposed) throw StateError('终端已断开');
    final tab = ShellTab(++_next, cwd, _changed, title);
    _tabs[tab.id] = tab;
    select(tab);
    await tab.open(command);
    return tab;
  }

  void close(ShellTab tab) {
    if (_tabs.remove(tab.id) == null) return;
    if (_selection[tab.cwd] == tab.id) _selection.remove(tab.cwd);
    tab.close();
    _changed();
  }

  void endAll() {
    for (final t in _tabs.values) {
      t.close();
    }
    _tabs.clear();
    _selection.clear();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _pty.setMethodCallHandler(null);
    endAll();
    super.dispose();
  }
}

class ShellTab {
  ShellTab(this.id, this.cwd, this.changed, String? label)
    : title = label ?? 'Bash $id' {
    _bytes.stream.transform(const Utf8Decoder(allowMalformed: true)).listen((
      s,
    ) {
      if (!_closed) terminal.write(s);
    });
    terminal.onOutput = send;
    terminal.onResize = (c, r, _, _) {
      _resize?.cancel();
      if (c >= 2 && r >= 2)
        _resize = Timer(const Duration(milliseconds: 55), () => resize(c, r));
    };
  }
  final int id;
  final String cwd;
  final String title;
  final VoidCallback changed;
  final terminal = Terminal(maxLines: 5000);
  final controller = TerminalController();
  final _bytes = StreamController<List<int>>(sync: true);
  Timer? _resize;
  bool _closed = false, ready = false, exited = false;
  void add(Uint8List raw) {
    if (!_closed && !exited) _bytes.add(raw);
  }

  String selection({bool all = false}) {
    final r = controller.selection;
    if (r == null && !all) return '';
    return terminal.buffer.getText(r).trimRight();
  }

  Future<void> open(String? command) async {
    try {
      await _pty.invokeMethod('open', {
        'id': id,
        'cwd': cwd,
        'cols': terminal.viewWidth,
        'rows': terminal.viewHeight,
      });
      if (_closed || exited) return;
      ready = true;
      resize(terminal.viewWidth, terminal.viewHeight);
      if (command != null) send('$command\r');
      changed();
    } catch (e) {
      finish('启动失败。$e');
    }
  }

  void send(String text) {
    if (!ready || exited || _closed || text.isEmpty) return;
    _invoke('input', {'data': text});
  }

  void resize(int cols, int rows) {
    if (!ready || exited || _closed || cols < 2 || rows < 2) return;
    _invoke('resize', {'cols': cols, 'rows': rows});
  }

  Future<void> _invoke(String method, Map<String, dynamic> args) async {
    try {
      await _pty.invokeMethod(method, {'id': id, ...args});
    } catch (e) {
      if (!_closed) finish('终端通信中断。$e');
    }
  }

  void finish([String status = '进程已退出']) {
    if (_closed || exited) return;
    exited = true;
    ready = false;
    terminal.write('\r\n\x1b[90m[$status]\x1b[0m\r\n');
    changed();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _resize?.cancel();
    terminal.onResize = null;
    terminal.onOutput = null;
    _bytes.close();
    unawaited(_invoke('close', {}));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.clearSelection();
      controller.dispose();
    });
  }
}

class TerminalPane extends StatefulWidget {
  const TerminalPane({
    super.key,
    required this.tabs,
    required this.cwd,
    required this.onQuote,
  });
  final ShellTabs tabs;
  final String cwd;
  final ValueChanged<String> onQuote;
  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

class _TerminalPaneState extends State<TerminalPane> {
  double size = 13;
  bool entry = false;
  final command = TextEditingController();
  final strip = ScrollController();
  ShellTab? get current => widget.tabs.current(widget.cwd);
  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(TerminalPane old) {
    super.didUpdateWidget(old);
    if (old.cwd != widget.cwd) {
      command.clear();
      _attach();
    }
  }

  void _attach() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && current == null) _new();
    });
  }

  @override
  void dispose() {
    command.dispose();
    strip.dispose();
    super.dispose();
  }

  void message(String s) {
    if (mounted)
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(s), duration: const Duration(seconds: 2)),
        );
  }

  Future<void> _new() async {
    try {
      await widget.tabs.create(widget.cwd);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && strip.hasClients)
          strip.jumpTo(strip.position.maxScrollExtent);
      });
    } catch (e) {
      message(e.toString());
    }
  }

  Future<void> _close(ShellTab t) async {
    if (!t.exited) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('结束 ${t.title}？'),
          content: const Text('此标签中的 Shell、开发服务器和后台作业将一起停止。仅收起右侧面板可以保持它们运行。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('结束终端'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    widget.tabs.close(t);
  }

  Future<void> _paste(ShellTab t) async {
    final v = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (v == null || !mounted || v.isEmpty || current != t) return;
    if (utf8.encode(v).length > 64000) {
      message('粘贴内容超过 64 KB');
      return;
    }
    if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(v)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('粘贴到终端？'),
          content: const Text('剪贴板包含换行或控制字符，可能立即执行命令。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('粘贴'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || current != t) return;
    }
    t.terminal.paste(v);
  }

  void _act(String action, ShellTab t) {
    switch (action) {
      case 'copy':
        final text = t.selection(all: true);
        if (text.isNotEmpty) {
          Clipboard.setData(ClipboardData(text: text));
          message('已复制');
        }
      case 'quote':
        final text = t.selection();
        if (text.isEmpty) {
          message('长按选中希望引用的终端输出');
          return;
        }
        if (text.length > 24000) {
          message('选区过长，请缩小后重试');
          return;
        }
        widget.onQuote('终端 · ${t.cwd}\n$text');
      case 'clear':
        t.terminal.write('\x1b[2J\x1b[3J\x1b[H');
        t.send('\x0c');
      case 'plus':
        setState(() => size = (size + 1).clamp(10.0, 21.0));
      case 'minus':
        setState(() => size = (size - 1).clamp(10.0, 21.0));
    }
  }

  Widget button(IconData icon, String tip, VoidCallback? callback) =>
      IconButton(
        tooltip: tip,
        icon: Icon(icon, size: 17),
        onPressed: callback,
        constraints: const BoxConstraints.tightFor(width: 35, height: 36),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        padding: EdgeInsets.zero,
      );
  Widget _key(String text, VoidCallback? action) => Padding(
    padding: const EdgeInsets.only(right: 5),
    child: OutlinedButton(
      onPressed: action,
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(35, 36),
      ),
      child: Text(
        text,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.tabs,
    builder: (context, _) {
      final t = current,
          tabs = widget.tabs.forProject(widget.cwd),
          c = Theme.of(context).colorScheme;
      return Column(
        children: [
          SizedBox(
            height: 44,
            child: Row(
              children: [
                Expanded(
                  child: ListView(
                    controller: strip,
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final tab in tabs)
                        Material(
                          color: tab == t
                              ? c.primary.withValues(alpha: .09)
                              : Colors.transparent,
                          child: InkWell(
                            onTap: () => widget.tabs.select(tab),
                            child: Row(
                              children: [
                                const SizedBox(width: 11),
                                Icon(
                                  Icons.terminal_rounded,
                                  size: 15,
                                  color: tab.ready ? c.primary : c.outline,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  tab.title,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: tab == t
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                                button(Icons.close, '关闭终端', () => _close(tab)),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                button(Icons.add, '新建终端', _new),
                if (t != null) ...[
                  button(
                    Icons.content_paste_outlined,
                    '粘贴',
                    t.ready ? () => _paste(t) : null,
                  ),
                  PopupMenuButton<String>(
                    tooltip: '终端选项',
                    icon: const Icon(Icons.more_horiz, size: 19),
                    onSelected: (s) => _act(s, t),
                    itemBuilder: (_) => [
                      for (final v in [
                        (
                          'copy',
                          t.controller.selection == null ? '复制终端记录' : '复制选区',
                        ),
                        ('quote', '引用选区到对话'),
                        ('clear', '清屏'),
                        ('plus', '放大文字'),
                        ('minus', '缩小文字'),
                      ])
                        PopupMenuItem(value: v.$1, child: Text(v.$2)),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (t == null)
            Expanded(
              child: Center(
                child: OutlinedButton.icon(
                  onPressed: _new,
                  icon: const Icon(Icons.add),
                  label: const Text('新建 Bash 终端'),
                ),
              ),
            )
          else ...[
            Expanded(
              child: ColoredBox(
                color: const Color(0xff1e1e1e),
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: TerminalView(
                    t.terminal,
                    key: ValueKey(t.id),
                    controller: t.controller,
                    textStyle: TerminalStyle(fontSize: size, height: 1.35),
                    autofocus: false,
                    alwaysShowCursor: true,
                    deleteDetection: true,
                    readOnly: t.exited,
                    keyboardType: TextInputType.visiblePassword,
                  ),
                ),
              ),
            ),
            if (entry && t.ready)
              Row(
                children: [
                  const SizedBox(width: 10),
                  Text(r'$', style: TextStyle(color: c.primary)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: command,
                      autofocus: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      style: const TextStyle(
                        fontSize: 13,
                        fontFamily: 'monospace',
                      ),
                      decoration: const InputDecoration(
                        hintText: '输入命令',
                        border: InputBorder.none,
                      ),
                      onSubmitted: (_) => _submit(t),
                    ),
                  ),
                  button(
                    Icons.arrow_circle_right_rounded,
                    '运行',
                    () => _submit(t),
                  ),
                ],
              ),
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  button(
                    entry
                        ? Icons.keyboard_hide_outlined
                        : Icons.keyboard_alt_outlined,
                    '切换命令输入框',
                    () => setState(() => entry = !entry),
                  ),
                  Expanded(
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        _key('Ctrl+C', t.ready ? () => t.send('\x03') : null),
                        for (final k in [
                          ('Tab', TerminalKey.tab),
                          ('Esc', TerminalKey.escape),
                          ('↑', TerminalKey.arrowUp),
                          ('↓', TerminalKey.arrowDown),
                          ('←', TerminalKey.arrowLeft),
                          ('→', TerminalKey.arrowRight),
                          ('Enter', TerminalKey.enter),
                        ])
                          _key(
                            k.$1,
                            t.ready ? () => t.terminal.keyInput(k.$2) : null,
                          ),
                        _key('Ctrl+D', t.ready ? () => t.send('\x04') : null),
                        _key('Ctrl+Z', t.ready ? () => t.send('\x1a') : null),
                        _key('Ctrl+L', t.ready ? () => t.send('\x0c') : null),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
  void _submit(ShellTab t) {
    if (!t.ready || command.text.isEmpty) return;
    if (utf8.encode(command.text).length > 64000) {
      message('命令过长');
      return;
    }
    t.send('${command.text}\r');
    command.clear();
  }
}
