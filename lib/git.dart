import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'workspace_service.dart';

class Change {
  const Change(this.x, this.y, this.file);
  final String x, y, file;
  static Change from(List row) =>
      Change(row[0][0] as String, row[0][1] as String, row[1] as String);
  bool get conflict => x == 'U' || y == 'U' || x + y == 'AA' || x + y == 'DD';
  bool get index => x != '?' && x != ' ' && !conflict;
  bool get work => y != ' ' || conflict;
  bool get untracked => x == '?' && y == '?';
  String code(bool staged) => conflict
      ? '!'
      : staged
      ? x
      : y;
}

class GitPane extends StatefulWidget {
  const GitPane({
    super.key,
    required this.service,
    required this.onOpen,
    required this.onQuote,
    required this.dirty,
  });
  final WorkspaceService service;
  final ValueChanged<String> onOpen, onQuote;
  final int dirty;
  @override
  State<GitPane> createState() => _GitPaneState();
}

class _GitPaneState extends State<GitPane> {
  Map data = {};
  bool busy = true;
  String error = '';
  Change? current;
  bool staged = false;
  String? revision;
  List<String>? diff;
  bool history = false;
  ColorScheme get cs => Theme.of(context).colorScheme;
  List<Change> get items => [
    for (final row in data['entries'] ?? []) Change.from(row),
  ];
  List<Change> get stagedFiles => items.where((e) => e.index).toList();
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void toast(String message) {
    if (!mounted) return;
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _refresh([Map<String, dynamic>? edit]) async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      if (edit != null) {
        final done = await widget.service(edit);
        if (!mounted) return;
        if (edit['op'] == 'commit') toast(done['summary'] ?? '已在本地提交');
      }
      final now = await widget.service({'op': 'status'});
      if (mounted) data = now;
    } catch (e) {
      if (mounted) {
        error = e.toString();
        if (edit != null) data = {};
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _show({Change? file, bool index = false, String? hash}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final view = await widget.service({
        'op': 'diff',
        if (hash != null) 'revision': hash,
        if (file != null) 'path': file.file,
        'untracked': file?.untracked ?? false,
        'staged': index,
      });
      if (!mounted) return;
      current = file;
      staged = index;
      revision = hash;
      diff = (view['diff'] as String).split('\n');
    } catch (e) {
      if (mounted) error = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _init() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('创建本地 Git 仓库？'),
        content: Text('将在 ${widget.service.cwd} 创建 main 分支。现有文件不自动加入暂存区。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await _refresh({'op': 'init'});
  }

  Future<void> _commit() async {
    final change = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _CommitDialog(
        files: stagedFiles,
        user: data['user'] ?? '',
        email: data['email'] ?? '',
        branch: data['branch'] ?? 'HEAD',
        dirty: widget.dirty,
      ),
    );
    if (change != null && mounted)
      await _refresh({'op': 'commit', 'revision': data['revision'], ...change});
  }

  Future<void> _stage(Change e, bool index) async {
    if (busy || e.conflict) return;
    diff = null;
    await _refresh({'op': index ? 'unstage' : 'stage', 'path': e.file});
  }

  Widget _btn(IconData ico, String tip, VoidCallback? action) => IconButton(
    icon: Icon(ico, size: 18),
    tooltip: tip,
    onPressed: busy ? null : action,
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    constraints: const BoxConstraints.tightFor(width: 36, height: 38),
  );
  Widget _header(String title, List<Widget> actions, {Widget? back}) =>
      Container(
        height: 45,
        padding: const EdgeInsets.symmetric(horizontal: 5),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .5)),
          ),
        ),
        child: Row(
          children: [
            back ??
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(Icons.account_tree_outlined, size: 17),
                ),
            Expanded(
              child: Tooltip(
                message: title,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
            ...actions,
          ],
        ),
      );
  Color _mark(String code) => switch (code) {
    '?' || 'A' =>
      cs.brightness == Brightness.dark
          ? const Color(0xff62d6a2)
          : const Color(0xff138562),
    '!' || 'D' => cs.error,
    _ =>
      cs.brightness == Brightness.dark
          ? const Color(0xffefbd76)
          : const Color(0xff9b5700),
  };
  Widget _section(String title, List<Change> files, bool index) => Column(
    children: [
      ColoredBox(
        color: cs.surfaceContainerLow,
        child: Row(
          children: [
            const SizedBox(width: 13),
            Expanded(
              child: Text(
                '$title   ${files.length}',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
            ),
            _btn(
              Icons.difference_outlined,
              '查看${title}差异',
              files.any((e) => !e.untracked) ? () => _show(index: index) : null,
            ),
          ],
        ),
      ),
      for (final f in files)
        InkWell(
          onTap: busy ? null : () => _show(file: f, index: index),
          child: SizedBox(
            height: 43,
            child: Row(
              children: [
                SizedBox(
                  width: 35,
                  child: Center(
                    child: Text(
                      f.code(index),
                      style: TextStyle(
                        fontSize: 12,
                        color: _mark(f.code(index)),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Tooltip(
                    message: f.file,
                    child: Text(
                      f.file,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
                if (f.y != 'D' && f.x != 'D')
                  _btn(
                    Icons.edit_note,
                    '打开 ${f.file}',
                    () => widget.onOpen(f.file),
                  ),
                if (!f.conflict)
                  _btn(
                    index ? Icons.remove : Icons.add,
                    index ? '取消暂存 ${f.file}' : '暂存 ${f.file}',
                    () => _stage(f, index),
                  ),
              ],
            ),
          ),
        ),
    ],
  );
  Widget _notice(String text, {bool failure = false}) => Container(
    padding: const EdgeInsets.all(12),
    width: double.infinity,
    color: failure
        ? cs.errorContainer
        : cs.secondaryContainer.withValues(alpha: .3),
    child: SelectableText(
      text,
      style: TextStyle(
        fontSize: 12,
        color: failure ? cs.onErrorContainer : cs.onSurfaceVariant,
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    if (diff != null) return _detail();
    final staged = stagedFiles,
        working = items.where((c) => c.work).toList(),
        log = data['history'] ?? [];
    final missing = data['missing'] == true;
    final canCommit =
        staged.isNotEmpty &&
        !working.any((c) => c.conflict) &&
        data['more'] != true &&
        !busy &&
        error.isEmpty;
    return Column(
      children: [
        _header(
          history
              ? '提交历史'
              : '${data['branch'] ?? "Git"}   ${data['head'] ?? ""}',
          [
            if (!missing)
              _btn(
                history ? Icons.folder_copy_outlined : Icons.history,
                history ? '工作区更改' : '提交历史',
                () => setState(() => history = !history),
              ),
            _btn(Icons.refresh, '刷新 Git', () => _refresh()),
          ],
        ),
        if (busy) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              if (error.isNotEmpty) _notice(error, failure: true),
              if (missing) ...[
                _notice('${widget.service.cwd} 尚未创建 Git 仓库。'),
                Center(
                  child: TextButton.icon(
                    onPressed: busy ? null : _init,
                    icon: const Icon(Icons.add),
                    label: const Text('初始化 Git 仓库'),
                  ),
                ),
              ] else if (history) ...[
                if (log.isEmpty) _notice('还没有提交记录。'),
                for (final row in log)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.commit, size: 18),
                    title: Text(
                      row[3],
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${row[0]}   ${row[1]}   ${row[2]}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: busy ? null : () => _show(hash: row[0]),
                  ),
                if (log.length >= 20) _notice('显示最近 20 条提交。'),
              ] else if (!missing && data.isNotEmpty) ...[
                if (widget.dirty > 0)
                  _notice('有 ${widget.dirty} 份未保存草稿。Git 只读取已保存的文件。'),
                if (data['more'] == true) _notice('文件过多，列表未完整显示。请在终端核对后提交。'),
                if (working.any((e) => e.conflict))
                  _notice('存在合并冲突，请在终端中解决后刷新。', failure: true),
                if (staged.isNotEmpty) _section('已暂存', staged, true),
                if (working.isNotEmpty) _section('更改', working, false),
                if (items.isEmpty && !busy)
                  const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: Text('工作区干净')),
                  ),
              ],
            ],
          ),
        ),
        if (!missing && !history && data.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(10),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: canCommit ? _commit : null,
                icon: const Icon(Icons.check, size: 17),
                label: Text('提交已暂存更改  (${staged.length})'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _detail() {
    final rows = diff!;
    final title = revision ?? current?.file ?? (staged ? '已暂存' : '已跟踪文件');
    return Column(
      children: [
        _header(
          title,
          [
            if (current != null && !current!.conflict)
              _btn(
                staged ? Icons.remove : Icons.add,
                staged ? '取消暂存' : '暂存',
                () => _stage(current!, staged),
              ),
            _btn(
              Icons.copy,
              '复制差异',
              () => Clipboard.setData(ClipboardData(text: rows.join('\n'))),
            ),
            _btn(Icons.arrow_outward, '引用到对话', () {
              final text = rows.join('\n');
              if (text.length > 24000) {
                toast('差异过长，请选择单个文件');
                return;
              }
              widget.onQuote('$title\n$text');
            }),
          ],
          back: _btn(Icons.arrow_back, '返回 Git', () {
            diff = null;
            _refresh();
          }),
        ),
        if (rows.length == 1 && rows.first.isEmpty) _notice('没有可显示的差异，请返回后刷新。'),
        Expanded(
          child: SelectionArea(
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final s = rows[i];
                final color = s.startsWith('+')
                    ? _mark('A')
                    : s.startsWith('-')
                    ? cs.error
                    : s.startsWith('@@')
                    ? cs.primary
                    : cs.onSurface;
                return Container(
                  color: color == cs.onSurface
                      ? null
                      : color.withValues(alpha: .08),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    s,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.55,
                      color: color,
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

class _CommitDialog extends StatefulWidget {
  const _CommitDialog({
    required this.files,
    required this.user,
    required this.email,
    required this.branch,
    required this.dirty,
  });
  final List<Change> files;
  final String user, email, branch;
  final int dirty;
  @override
  State<_CommitDialog> createState() => _CommitDialogState();
}

class _CommitDialogState extends State<_CommitDialog> {
  late String user = widget.user, email = widget.email;
  String message = '';
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('提交到本地 ${widget.branch}'),
    scrollable: true,
    content: SizedBox(
      width: 410,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('仅提交以下暂存内容。本次身份只用于这次提交。不会运行钩子、签名或推送。'),
          if (widget.dirty > 0) const Text('未保存草稿不参与提交。'),
          for (final f in widget.files) Text('${f.x}   ${f.file}'),
          TextFormField(
            initialValue: user,
            onChanged: (s) => setState(() => user = s),
            decoration: const InputDecoration(labelText: '作者'),
          ),
          TextFormField(
            initialValue: email,
            onChanged: (s) => setState(() => email = s),
            decoration: const InputDecoration(labelText: '邮箱'),
          ),
          TextFormField(
            onChanged: (s) => setState(() => message = s),
            maxLines: 3,
            decoration: const InputDecoration(labelText: '提交说明'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed:
            user.trim().isEmpty ||
                !email.contains('@') ||
                message.trim().isEmpty
            ? null
            : () => Navigator.pop(context, <String, dynamic>{
                'user': user,
                'email': email,
                'message': message,
              }),
        child: const Text('确认本地提交'),
      ),
    ],
  );
}
