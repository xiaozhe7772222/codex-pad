import 'dart:convert';

import 'editor.dart';
import 'git.dart';
import 'workspace_service.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// File service requests travel via stdin, avoiding command-line size limits.
class Workbench extends StatefulWidget {
  const Workbench({
    super.key,
    required this.onRun,
    required this.onPanel,
    required this.mode,
    required this.cwd,
    required this.onQuote,
  });
  final Future<void> Function(String cwd, String command, String title) onRun;
  final ValueChanged<String> onPanel;
  final String mode, cwd;
  final ValueChanged<String> onQuote;
  @override
  WorkbenchState createState() => WorkbenchState();
}

const _editorLimit = 2 * 1024 * 1024;

class _Workspace {
  _Workspace(String cwd) : service = WorkspaceService(cwd);
  final WorkspaceService service;
  final dir = <String>[];
  final docs = <CodeBuffer>[];
  final search = SearchState();
  List entries = [];
  int pos = 0, total = 0;
  String error = '';
  bool files = false, hidden = false, scanned = false;
  CodeBuffer? file;
  void dispose() {
    for (final d in docs) {
      d.dispose();
    }
  }
}

class WorkbenchState extends State<Workbench> {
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
    w = _workspaces.putIfAbsent(widget.cwd, () => _Workspace(widget.cwd));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.mode == 'files' && w.file == null && !w.files) _list(w);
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
        'files' => Column(
          children: [
            if (w.docs.isNotEmpty) _tabs(w),
            Expanded(child: w.file == null ? _files() : _editor()),
          ],
        ),
        'git' => _gitView(),
        _ => const SizedBox.shrink(),
      },
    );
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
      final v = await s.service({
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

  Future<void> _open(
    _Workspace s,
    String name, {
    List<String>? directory,
    bool create = false,
    bool reload = false,
    int? line,
    int col = 0,
  }) async {
    final dir = List.of(directory ?? s.dir);
    final path = [...dir, name].join('/');
    final prev = s.docs.where((f) => f.path == path).firstOrNull;
    if (prev != null && !create && !reload) {
      _show(s, prev, line: line, col: col);
      return;
    }
    if (s.files || s != w) return;
    s.files = true;
    s.error = '';
    _paint(s);
    try {
      final v = await s.service({
        'op': create ? 'create' : 'read',
        'dir': dir,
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
      final doc = CodeBuffer(dir, name, v['sig'] as String, text, bom, crlf);
      if (doc.editor.text != text) {
        doc.dispose();
        throw const FormatException('文件含混合或特殊换行符。请在终端中处理以保留原始格式。');
      }
      if (prev != null) {
        s.docs[s.docs.indexOf(prev)] = doc;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          prev.dispose();
        });
      } else {
        s.docs.add(doc);
      }
      _show(s, doc, line: line, col: col);
    } catch (e) {
      if (mounted && s == w) _notice(e.toString());
    }
    s.files = false;
    _paint(s);
  }

  Future<void> _newFile(_Workspace s, {bool folder = false}) async {
    String value = '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(folder ? '新建文件夹' : '新建文本文件'),
        content: TextField(
          autofocus: true,
          onChanged: (v) => value = v,
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
          decoration: InputDecoration(hintText: folder ? '目录名称' : '文件名'),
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
    if (name == null || name.isEmpty || !mounted || s != w) return;
    if (!folder) {
      await _open(s, name, create: true);
      return;
    }
    try {
      await s.service({'op': 'mkdir', 'dir': s.dir, 'file': name});
      if (mounted && w == s) await _list(s, next: [...s.dir, name], page: 0);
    } catch (e) {
      _notice(e.toString());
    }
  }

  Widget _files() {
    final s = w;
    final path = [widget.cwd, ...s.dir].join('/');
    return Column(
      children: [
        _bar(
          s.dir.isEmpty ? widget.cwd : s.dir.last,
          [
            if (s.docs.isEmpty)
              _btn(Icons.search, '项目搜索  Ctrl+Shift+F', s.files ? null : search),
            _btn(
              Icons.create_new_folder_outlined,
              '新建文件夹',
              s.files ? null : () => _newFile(s, folder: true),
            ),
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
    if (f == null || s.files || !f.changed) return;
    final text = f.editor.text;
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
      final v = await s.service({
        'op': 'write',
        'dir': f.dir,
        'file': f.name,
        'sig': f.sig,
        'body': encoded,
      });
      if (v['body'] != encoded)
        throw const FormatException('写回校验失败，请复制草稿并核对磁盘内容');
      if (mounted) f.saved(text, v['sig'] as String);
      if (mounted && w == s) _notice('已保存并核对内容');
    } catch (e) {
      s.error = e.toString();
    }
    s.files = false;
    _paint(s);
  }

  int get dirtyCount => _workspaces.values.fold(
    0,
    (n, s) => n + s.docs.where((d) => d.dirty.value).length,
  );

  void _show(_Workspace s, CodeBuffer f, {int? line, int col = 0}) {
    if (!mounted) return;
    s.file = f;
    s.error = '';
    _paint(s);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || s != w || s.file != f || widget.mode != 'files') return;
      f.go(
        line ?? (f.editor.index2lineIndex(f.editor.selection.extentIndex) + 1),
        line != null ? col : f.editor.selection.extentOffset,
      );
      if (line != null && f.dirty.value) _notice('当前文件有未保存更改，搜索行号来自磁盘版本');
    });
  }

  Future<void> search() async {
    final s = w;
    final row = await showDialog<List>(
      context: context,
      builder: (context) => ProjectSearch(service: s.service, state: s.search),
    );
    if (!mounted || row == null || w != s) return;
    await openPath(row[0] as String, line: row[1] as int, col: row[3] as int);
  }

  Future<void> openPath(String path, {int? line, int col = 0}) async {
    final parts = path.split('/');
    if (parts.any((p) => ['', '.', '..'].contains(p))) return;
    final file = parts.removeLast();
    if (widget.mode != 'files') widget.onPanel('files');
    await _open(w, file, directory: parts, line: line, col: col);
  }

  void browse() {
    if (w.files) return;
    final dir = w.file?.dir;
    w.file = null;
    w.error = '';
    _list(w, next: dir, page: dir == null ? w.pos : 0);
  }

  Future<bool> _confirm(
    String title,
    String description,
    String button,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: SelectableText(description)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text(button),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _close(_Workspace s, CodeBuffer f) async {
    if (s.files) return;
    if (f.changed && !await _confirm('放弃未保存的更改？', f.path, '放弃并关闭')) return;
    if (!mounted || w != s || s.files) return;
    final index = s.docs.indexOf(f);
    if (index < 0) return;
    s.docs.removeAt(index);
    if (f == s.file) {
      if (s.docs.isEmpty) {
        browse();
      } else {
        _show(s, s.docs[index.clamp(0, s.docs.length - 1)]);
      }
    }
    _paint(s);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      f.dispose();
    });
  }

  Future<void> _reload(_Workspace s, CodeBuffer f) async {
    if (f.changed &&
        !await _confirm('重新读取磁盘版本？', '这会放弃当前标签未保存的更改。\n${f.path}', '重新读取'))
      return;
    if (mounted && s == w && f == s.file)
      await _open(s, f.name, directory: f.dir, reload: true);
  }

  Future<void> _go(CodeBuffer f) async {
    String input = '';
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('跳转到行  1–${f.editor.lineCount}'),
        content: TextField(
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (s) => input = s,
          decoration: const InputDecoration(hintText: '行号'),
          onSubmitted: (v) => Navigator.pop(d, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, input),
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    if (!mounted || w.file != f || v == null) return;
    final n = int.tryParse(v);
    if (n == null || n < 1 || n > f.editor.lineCount) {
      _notice('行号超出范围');
      return;
    }
    f.focus.requestFocus();
    f.go(n);
  }

  Future<void> _run(_Workspace s, CodeBuffer f) async {
    final cmd = runCommandFor(f.path);
    if (cmd == null || s.files) return;
    final changed = f.changed;
    if (!await _confirm(
      changed ? '保存并在终端运行？' : '在终端运行？',
      '${s.service.cwd}\n$cmd\n\n手动终端可联网，也可访问 Ubuntu 用户目录。请仅运行可信代码。',
      changed ? '保存并运行' : '运行一次',
    ))
      return;
    if (!mounted || w != s || s.file != f) return;
    if (changed) await _save(s);
    if (!mounted || w != s || s.file != f || f.changed || s.files) return;
    try {
      final now = await s.service({
        'op': 'check',
        'file': f.name,
        'dir': f.dir,
      });
      if (!mounted || w != s || s.file != f || f.changed) return;
      if (now['sig'] != f.sig) {
        _notice('磁盘文件有更新，请重新读取后确认运行');
        return;
      }
      await widget.onRun(s.service.cwd, cmd, f.name);
    } catch (e) {
      _notice(e.toString());
    }
  }

  Widget _tabs(_Workspace s) => Container(
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: stroke)),
    ),
    height: 40,
    child: Row(
      children: [
        _btn(
          Icons.folder_open_outlined,
          '文件列表',
          s.files ? null : browse,
          active: s.file == null,
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final f in s.docs)
                  _DocTab(
                    key: ObjectKey(f),
                    file: f,
                    selected: s.file == f,
                    select: () => s.files ? null : _show(s, f),
                    close: () => _close(s, f),
                  ),
              ],
            ),
          ),
        ),
        _btn(Icons.search, '项目搜索  Ctrl+Shift+F', s.files ? null : search),
      ],
    ),
  );

  Widget _editor() {
    final s = w, f = s.file!;
    final e = f.editor;
    final cmd = runCommandFor(f.path);
    return Column(
      children: [
        Container(
          height: 42,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: stroke)),
          ),
          child: Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: f.path,
                  child: Text(
                    f.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              if (cmd != null)
                _btn(
                  Icons.play_arrow_rounded,
                  '运行文件',
                  s.files ? null : () => _run(s, f),
                ),
              _btn(Icons.undo_rounded, '撤销', s.files ? null : e.undo),
              _btn(Icons.redo_rounded, '重做', s.files ? null : e.redo),
              _btn(Icons.manage_search, '查找  Ctrl+F', f.find.findMode),
              ValueListenableBuilder<bool>(
                valueListenable: f.dirty,
                builder: (_, changed, __) => _btn(
                  Icons.save_outlined,
                  '保存  Ctrl+S',
                  s.files || !changed ? null : () => _save(s),
                  active: changed,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '编辑器操作',
                icon: const Icon(Icons.more_horiz, size: 19),
                constraints: const BoxConstraints(minWidth: 175),
                padding: EdgeInsets.zero,
                onSelected: (key) {
                  if (!mounted || f != w.file) return;
                  switch (key) {
                    case 'wrap':
                      setState(() => f.wrap = !f.wrap);
                    case 'find':
                      f.find.replaceMode();
                    case 'line':
                      _go(f);
                    case 'reload':
                      _reload(s, f);
                    case 'copy':
                      _copy(e.text);
                    case 'quote':
                      _share(
                        f.path,
                        e.selectedText.isEmpty ? e.text : e.selectedText,
                      );
                    case 'paste':
                      e.paste();
                    case 'all':
                      e.selectAll();
                    case 'indent':
                      e.applyIndent();
                    case 'outdent':
                      e.applyOutdent();
                    case 'close':
                      _close(s, f);
                  }
                },
                itemBuilder: (_) => [
                  for (final a in {
                    'quote': '引用到对话',
                    'find': '查找并替换   Ctrl+H',
                    'line': '跳转到行   Ctrl+G',
                    'wrap': f.wrap ? '关闭自动换行' : '自动换行',
                    'indent': '增加缩进',
                    'outdent': '减少缩进',
                    'copy': '复制全文',
                    'all': '全选',
                    'paste': '粘贴',
                    'reload': '从磁盘重新读取',
                    'close': '关闭文件',
                  }.entries)
                    PopupMenuItem(
                      value: a.key,
                      height: 39,
                      child: Text(
                        a.value,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (s.files) _progress,
        if (s.error.isNotEmpty)
          Material(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Row(
              children: [
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.error,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                _btn(Icons.close, '关闭提示', () => setState(() => s.error = '')),
              ],
            ),
          ),
        Expanded(
          child: SourceEditor(
            key: ObjectKey(f),
            buffer: f,
            saving: s.files,
            onSave: () => _save(s),
            onGo: () => _go(f),
            onSearch: search,
          ),
        ),
      ],
    );
  }

  Widget _gitView() => GitPane(
    key: ValueKey(widget.cwd),
    service: w.service,
    onOpen: openPath,
    onQuote: widget.onQuote,
    dirty: w.docs.where((f) => f.dirty.value).length,
  );
}

class _DocTab extends StatefulWidget {
  const _DocTab({
    super.key,
    required this.file,
    required this.selected,
    required this.select,
    required this.close,
  });
  final CodeBuffer file;
  final bool selected;
  final VoidCallback select, close;
  @override
  State<_DocTab> createState() => _DocTabState();
}

class _DocTabState extends State<_DocTab> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_DocTab old) {
    super.didUpdateWidget(old);
    if (widget.selected && !old.selected) _reveal();
  }

  void _reveal() {
    if (widget.selected)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.selected)
          Scrollable.ensureVisible(context, alignment: .5);
      });
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.file, cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: f.path,
      child: InkWell(
        onTap: widget.select,
        child: Container(
          padding: const EdgeInsets.only(left: 8),
          height: 39,
          constraints: const BoxConstraints(maxWidth: 190),
          decoration: BoxDecoration(
            color: widget.selected ? cs.primary.withValues(alpha: .08) : null,
            border: Border(
              bottom: BorderSide(
                color: widget.selected ? cs.primary : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: f.dirty,
                builder: (_, v, __) => Icon(
                  v ? Icons.circle : Icons.code,
                  size: v ? 9 : 15,
                  color: v || widget.selected
                      ? cs.primary
                      : cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  f.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: widget.selected ? FontWeight.w600 : null,
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭 ${f.name}',
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 32,
                ),
                onPressed: widget.close,
                icon: const Icon(Icons.close, size: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
