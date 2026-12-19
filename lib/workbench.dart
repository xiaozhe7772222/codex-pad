import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// File service requests travel via stdin, avoiding command-line size limits.
class Workbench extends StatefulWidget {
  const Workbench({
    super.key,
    required this.run,
    required this.mode,
    required this.cwd,
    required this.onQuote,
  });
  final Future<String> Function(String command) run;
  final String mode, cwd;
  final ValueChanged<String> onQuote;
  @override
  State<Workbench> createState() => _WorkbenchState();
}

const _editorLimit = 2 * 1024 * 1024;
const _runtime = MethodChannel('pad/runtime');

class _Draft {
  _Draft(this.dir, this.name, this.sig, this.base, this.bom, this.crlf);
  final List<String> dir;
  final String name;
  String sig, base;
  final bool bom, crlf;
  String? text;
  String get path => [...dir, name].join('/');
  bool get changed => text != null && text != base;
}

class _Workspace {
  final dir = <String>[];
  final editor = TextEditingController();
  List<dynamic> entries = [];
  int pos = 0, total = 0;
  String error = '', gitError = '', git = '';
  bool files = false, hidden = false, scanned = false, gitBusy = false;
  bool staged = false, readOnly = false;
  _Draft? file;
  void dispose() {
    editor.dispose();
  }
}

class _WorkbenchState extends State<Workbench> {
  final _workspaces = <String, _Workspace>{};
  late _Workspace w;
  Color get subdued => Theme.of(context).colorScheme.onSurfaceVariant;
  Color get stroke => Theme.of(context).dividerColor.withValues(alpha: .24);
  Color get tint =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: .045);
  Color get accent => Theme.of(context).colorScheme.primary;
  bool get dark => Theme.of(context).brightness == Brightness.dark;
  TextStyle get mono =>
      const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.55);
  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(Workbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.cwd != oldWidget.cwd || widget.mode != oldWidget.mode) _attach();
  }

  void _attach() {
    w = _workspaces.putIfAbsent(widget.cwd, _Workspace.new);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.mode == 'files' && w.file == null && !w.files) _list(w);
      if (widget.mode == 'git' && !w.gitBusy) _git(w);
    });
  }

  @override
  void dispose() {
    for (final s in _workspaces.values) {
      s.dispose();
    }
    super.dispose();
  }

  void _paint(_Workspace s) {
    if (mounted && identical(s, w)) setState(() {});
  }

  void _notice(String text) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  void _copy(String value) {
    Clipboard.setData(ClipboardData(text: value));
    _notice('已复制');
  }

  void _share(String name, String text) {
    if (text.length > 24000) {
      _notice('内容较长，请先选中需要引用的部分');
      return;
    }
    widget.onQuote('$name\n$text');
  }

  Widget _btn(
    IconData icon,
    String label,
    VoidCallback? action, {
    bool active = false,
  }) {
    return IconButton(
      icon: Icon(icon, size: 17),
      tooltip: label,
      onPressed: action,
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      visualDensity: VisualDensity.standard,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: active ? accent : subdued,
        backgroundColor: active ? tint : null,
      ),
    );
  }

  Widget _bar(
    String title,
    List<Widget> actions, {
    Widget? leading,
    String? tip,
  }) {
    return Container(
      height: 44,
      padding: EdgeInsets.only(left: leading == null ? 13 : 3, right: 5),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: stroke)),
      ),
      child: Row(
        children: [
          ?leading,
          Expanded(
            child: Tooltip(
              message: tip ?? title,
              child: Text(
                title,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }

  Widget _empty(IconData icon, String text, {VoidCallback? retry}) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 24, color: subdued),
            const SizedBox(height: 10),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.6, color: subdued),
            ),
            if (retry != null)
              TextButton(onPressed: retry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }

  Widget get _progress => const LinearProgressIndicator(minHeight: 2);
  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: switch (widget.mode) {
        'files' => w.file == null ? _files() : _editor(),
        'git' => _gitView(),
        _ => const SizedBox.shrink(),
      },
    );
  }

  Future<Map<String, dynamic>> _fileAction(Map<String, dynamic> q) async {
    final raw = await _runtime.invokeMethod<String>('workspace', {
      'cwd': widget.cwd,
      'json': jsonEncode(q),
    });
    if (raw == null) throw const FormatException('文件服务没有返回数据');
    final v = jsonDecode(raw) as Map<String, dynamic>;
    if (v.containsKey('error')) throw FormatException(v['error'].toString());
    return v;
  }

  Future<void> _list(
    _Workspace s, {
    List<String>? next,
    int? page,
    bool? hidden,
  }) async {
    if (s.files) return;
    final path = next ?? List<String>.of(s.dir);
    s.files = true;
    s.error = '';
    _paint(s);
    try {
      final v = await _fileAction({
        'op': 'list',
        'dir': path,
        'pos': page ?? s.pos,
        'dot': hidden ?? s.hidden,
      });
      s.entries = v['entries'] as List;
      s.dir
        ..clear()
        ..addAll(path);
      s.total = v['total'] as int;
      s.pos = v['pos'] as int;
      s.hidden = hidden ?? s.hidden;
    } catch (e) {
      s.error = e.toString();
    }
    s.files = false;
    s.scanned = true;
    _paint(s);
  }

  Future<void> _open(_Workspace s, String name, {bool create = false}) async {
    if (s.files || s != w) return;
    s.files = true;
    s.error = '';
    _paint(s);
    try {
      final v = await _fileAction({
        'op': create ? 'create' : 'read',
        'dir': s.dir,
        'file': name,
      });
      if (!mounted) return;
      final bytes = base64Decode(v['body'] as String);
      final bom =
          bytes.length >= 3 &&
          bytes[0] == 239 &&
          bytes[1] == 187 &&
          bytes[2] == 191;
      final original = utf8.decode(bytes);
      final crlf =
          original.contains('\r\n') &&
          !original.replaceAll('\r\n', '').contains('\n');
      final text = crlf ? original.replaceAll('\r\n', '\n') : original;
      s.readOnly = bytes.length > _editorLimit;
      s.file = _Draft(
        List.of(s.dir),
        name,
        v['sig'] as String,
        text,
        bom,
        crlf,
      );
      s.editor.text = text;
    } catch (e) {
      if (mounted && s == w) _notice(e.toString());
    }
    s.files = false;
    _paint(s);
  }

  Future<void> _newFile(_Workspace s) async {
    String value = '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建文本文件'),
        content: TextField(
          autofocus: true,
          onChanged: (v) => value = v,
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
          decoration: const InputDecoration(hintText: '文件名'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, value.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty && mounted && s == w)
      _open(s, name, create: true);
  }

  Widget _files() {
    final s = w;
    final path = [widget.cwd, ...s.dir].join('/');
    return Column(
      children: [
        _bar(
          s.dir.isEmpty ? widget.cwd : s.dir.last,
          [
            _btn(
              Icons.note_add_outlined,
              '新建文本文件',
              s.files ? null : () => _newFile(s),
            ),
            _btn(
              s.hidden
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              '显示隐藏文件',
              s.files ? null : () => _list(s, hidden: !s.hidden, page: 0),
              active: s.hidden,
            ),
            _btn(Icons.refresh_rounded, '刷新', s.files ? null : () => _list(s)),
          ],
          tip: path,
          leading: _btn(
            Icons.arrow_upward_rounded,
            '上级目录',
            s.files || s.dir.isEmpty
                ? null
                : () => _list(
                    s,
                    next: s.dir.sublist(0, s.dir.length - 1),
                    page: 0,
                  ),
          ),
        ),
        if (s.files) _progress,
        Expanded(
          child: s.error.isNotEmpty
              ? _empty(Icons.error_outline, s.error, retry: () => _list(s))
              : s.entries.isEmpty
              ? _empty(Icons.folder_open_rounded, s.scanned ? '目录为空' : '正在读取…')
              : ListView.builder(
                  key: ValueKey('$path:${s.pos}'),
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  itemCount: s.entries.length,
                  itemBuilder: (context, i) {
                    final entry = s.entries[i] as List;
                    final name = entry[0] as String, kind = entry[1] as String;
                    final bytes = entry[2] as int;
                    return ListTile(
                      dense: true,
                      horizontalTitleGap: 8,
                      minLeadingWidth: 20,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                      ),
                      enabled: kind != 'x' && !s.files,
                      leading: Icon(
                        kind == 'd'
                            ? Icons.folder
                            : kind == 'x'
                            ? Icons.link
                            : Icons.description_outlined,
                        size: 18,
                        color: kind == 'd' ? const Color(0xff588ed4) : subdued,
                      ),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                      trailing: kind == 'd'
                          ? const Icon(Icons.chevron_right, size: 16)
                          : Text(
                              kind == 'x' ? '不跟随链接' : _size(bytes),
                              style: TextStyle(fontSize: 11, color: subdued),
                            ),
                      onTap: () => kind == 'd'
                          ? _list(s, next: [...s.dir, name], page: 0)
                          : _open(s, name),
                    );
                  },
                ),
        ),
        if (s.total > 100)
          Row(
            children: [
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${s.pos + 1}–${s.pos + s.entries.length} / ${s.total}',
                  style: mono,
                ),
              ),
              _btn(
                Icons.chevron_left,
                '上一页',
                s.files || s.pos == 0
                    ? null
                    : () => _list(s, page: s.pos - 100),
              ),
              _btn(
                Icons.chevron_right,
                '下一页',
                s.files || s.pos + 100 >= s.total
                    ? null
                    : () => _list(s, page: s.pos + 100),
              ),
            ],
          ),
      ],
    );
  }

  String _size(int bytes) => bytes < 1024
      ? '$bytes B'
      : bytes < (1024 * 1024)
      ? '${(bytes / 1024).toStringAsFixed(1)} KiB'
      : '${(bytes / 1048576).toStringAsFixed(1)} MiB';
  Future<void> _save(_Workspace s) async {
    final f = s.file;
    if (f == null || s.files || !f.changed || s.readOnly) return;
    final text = s.editor.text;
    final payload = <int>[
      if (f.bom) ...[239, 187, 191],
      ...utf8.encode(
        f.crlf ? text.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n') : text,
      ),
    ];
    if (payload.length > _editorLimit) {
      _notice('编辑保存上限为 2 MiB，草稿已保留');
      return;
    }
    s.error = '';
    s.files = true;
    _paint(s);
    try {
      final encoded = base64Encode(payload);
      final v = await _fileAction({
        'op': 'write',
        'dir': f.dir,
        'file': f.name,
        'sig': f.sig,
        'body': encoded,
      });
      if (v['body'] != encoded)
        throw const FormatException('写回校验失败，请复制草稿并核对磁盘内容');
      f.sig = v['sig'] as String;
      f.base = text;
      if (mounted && w == s) _notice('已保存并核对内容');
    } catch (e) {
      s.error = e.toString();
    }
    s.files = false;
    _paint(s);
  }

  Future<void> _back(_Workspace s) async {
    if (s.files) return;
    if (s.file?.changed == true) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('放弃未保存的更改？'),
          content: Text(s.file!.name),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('继续编辑'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('放弃更改'),
            ),
          ],
        ),
      );
      if (leave != true || !mounted || s != w) return;
    }
    s.file = null;
    s.error = '';
    s.editor.clear();
    _list(s);
  }

  Widget _editor() {
    final s = w, f = s.file!;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            _save(s),
      },
      child: Column(
        children: [
          _bar(
            '${f.changed ? "• " : ""}${f.name}',
            [
              _btn(Icons.copy_outlined, '复制全文', () => _copy(s.editor.text)),
              _btn(Icons.arrow_outward_rounded, '引用到对话', () {
                final sel = s.editor.selection;
                final text = sel.isValid && !sel.isCollapsed
                    ? sel.textInside(s.editor.text)
                    : s.editor.text;
                _share(f.path, text);
              }),
              _btn(
                Icons.save_outlined,
                '保存  Ctrl+S',
                !f.changed || s.files || s.readOnly ? null : () => _save(s),
                active: f.changed,
              ),
            ],
            tip: f.path,
            leading: _btn(
              Icons.arrow_back_rounded,
              '文件列表',
              s.files ? null : () => _back(s),
            ),
          ),
          if (s.files) _progress,
          if (s.error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                s.error,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          Expanded(
            child: TextField(
              controller: s.editor,
              onChanged: (text) {
                f.text = text;
                setState(() {});
              },
              readOnly: s.readOnly || s.files,
              style: mono,
              textAlignVertical: TextAlignVertical.top,
              maxLines: null,
              minLines: null,
              expands: true,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              smartQuotesType: SmartQuotesType.disabled,
              smartDashesType: SmartDashesType.disabled,
              decoration: const InputDecoration(
                contentPadding: EdgeInsets.all(12),
                border: InputBorder.none,
              ),
            ),
          ),
          Container(
            color: tint,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            width: double.infinity,
            child: Text(
              'UTF-8${f.bom ? " BOM" : ""}   ·   ${f.crlf ? "CRLF" : "LF"}   ·   ${s.readOnly
                  ? "超过 2 MiB，仅供查看"
                  : f.changed
                  ? "尚未保存"
                  : "已同步"}',
              style: TextStyle(color: subdued, fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _git(_Workspace s, {bool? staged}) async {
    if (s.gitBusy || s != w) return;
    s.gitBusy = true;
    s.staged = staged ?? s.staged;
    s.gitError = '';
    s.git = '';
    _paint(s);
    const git =
        'git --no-pager --no-optional-locks -c color.ui=false -c core.quotepath=false -c core.fsmonitor=false';
    try {
      final cmd =
          '$git status -sb && printf "\\n" && $git diff ${s.staged ? "--cached" : ""} --no-ext-diff --no-textconv --stat --patch';
      s.git = await widget.run(cmd);
    } catch (e) {
      s.gitError = e.toString();
    }
    s.gitBusy = false;
    _paint(s);
  }

  Widget _gitView() {
    final s = w;
    final raw = s.git, lines = raw.split('\n');
    final branch = lines.first.startsWith('## ')
        ? lines.first.substring(3)
        : 'Git';
    final noRepo = raw.contains('not a git repository');
    final shown = lines.take(1800).toList();
    return Column(
      children: [
        _bar(branch, [
          _btn(
            Icons.copy_outlined,
            '复制 Git 输出',
            raw.isEmpty ? null : () => _copy(raw),
          ),
          _btn(
            Icons.arrow_outward_rounded,
            '引用到对话',
            raw.isEmpty ? null : () => _share('Git · ${widget.cwd}', raw),
          ),
          _btn(Icons.refresh_rounded, '刷新', s.gitBusy ? null : () => _git(s)),
        ]),
        if (s.gitBusy) _progress,
        if (!noRepo)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                for (final staged in [false, true])
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: staged == s.staged
                            ? tint
                            : Colors.transparent,
                        foregroundColor: staged == s.staged ? accent : subdued,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: s.gitBusy
                          ? null
                          : () => _git(s, staged: staged),
                      child: Text(staged ? '已暂存' : '未暂存'),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: s.gitError.isNotEmpty
              ? _empty(Icons.error_outline, s.gitError, retry: () => _git(s))
              : noRepo
              ? _empty(
                  Icons.account_tree_outlined,
                  '当前目录还没有 Git 仓库\n可在终端运行 git init',
                )
              : raw.isEmpty
              ? const SizedBox.shrink()
              : SelectionArea(
                  child: ListView.builder(
                    key: ValueKey('${widget.cwd}:${s.staged}'),
                    padding: const EdgeInsets.only(bottom: 18),
                    itemCount:
                        shown.length + (lines.length > shown.length ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == shown.length)
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('仅展示前 1800 行'),
                        );
                      final line = shown[i];
                      final add = line.startsWith('+'),
                          remove = line.startsWith('-');
                      final Color? color = add
                          ? (dark
                                ? const Color(0xff9be7b0)
                                : const Color(0xff176738))
                          : remove
                          ? (dark
                                ? const Color(0xffffb2ac)
                                : const Color(0xffac3535))
                          : line.startsWith('@@')
                          ? accent
                          : null;
                      return Container(
                        color: color?.withValues(alpha: .09),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          line,
                          style: mono.copyWith(
                            color: color,
                            fontWeight: line.startsWith('diff --')
                                ? FontWeight.w600
                                : null,
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
