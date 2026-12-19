import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A short-lived shell runs in the selected workspace. Only the terminal field
/// supplies raw commands. File names and document bytes travel as encoded data.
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

const _editorLimit = 28 * 1024;

// The directory fd is held from the first path traversal through rename. Do not
// traverse symlinks, open devices, silently clip content, or update in place.
const _fileCode = r'''
import base64, hashlib, json, os, stat, sys, fcntl, secrets
def reply(**fields):
    print("CPFILES1:"+json.dumps(fields,ensure_ascii=True,separators=(",",":"))+":END")
def check(test,msg):
    if not test: raise ValueError(msg)
def valid(name):
    return name not in ("", ".", "..") and "/" not in name and "\0" not in name
def read_document(fd):
    a=os.fstat(fd)
    check(stat.S_ISREG(a.st_mode),"仅能打开普通文件")
    check(a.st_size<=180*1024,"此文件超过 180 KiB，请在终端查看")
    os.lseek(fd,0,0)
    data=os.read(fd,a.st_size+1)
    b=os.fstat(fd)
    check(len(data)==a.st_size and a.st_mtime_ns==b.st_mtime_ns and a.st_ctime_ns==b.st_ctime_ns,"文件已变化，请重新打开")
    check(b"\0" not in data,"不支持二进制文件")
    data.decode("utf-8","strict")
    sig=hashlib.sha256(data+repr((a.st_dev,a.st_ino,a.st_mtime_ns,a.st_ctime_ns)).encode()).hexdigest()
    return data,sig
def run(q):
    dflags=os.O_DIRECTORY|os.O_RDONLY|os.O_NOFOLLOW
    df=os.open(".",dflags)
    for part in q["dir"]:
        check(valid(part),"目录名无效")
        nxt=os.open(part,dflags,dir_fd=df)
        os.close(df)
        df=nxt
    op=q["op"]
    if op=="list":
        items=[]
        with os.scandir(df) as scan:
            for x in scan:
                if not q["dot"] and x.name.startswith("."): continue
                try:
                    x.name.encode("utf-8")
                    info=x.stat(follow_symlinks=False)
                except (OSError, UnicodeError): continue
                kind="d" if stat.S_ISDIR(info.st_mode) else "f" if stat.S_ISREG(info.st_mode) else "x"
                items.append([x.name,kind,info.st_size])
        items.sort(key=lambda r:(r[1]!="d",r[0].casefold()))
        pos=min(q["pos"],max(0,(len(items)-1)//100*100))
        return reply(entries=items[pos:pos+100],pos=pos,total=len(items))
    name=q["file"]
    check(valid(name),"文件名无效")
    flags=os.O_NOFOLLOW|os.O_RDONLY|os.O_NONBLOCK
    if op=="create":
        fd=os.open(name,os.O_EXCL|os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o644,dir_fd=df)
    else:
        check(stat.S_ISREG(os.stat(name,dir_fd=df,follow_symlinks=False).st_mode),"不能打开目录、设备或符号链接")
        fd=os.open(name,flags,dir_fd=df)
    if op=="write":
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        old=os.fstat(fd)
        check(old.st_nlink==1 and old.st_uid==os.geteuid(),"请仅保存当前用户拥有的非硬链接文件")
        check(not set(os.listxattr(fd))-{"security.selinux"},"含扩展属性的文件请用专用工具编辑")
        def recheck():
            current=os.stat(name,dir_fd=df,follow_symlinks=False)
            check(os.path.samestat(current,old) and read_document(fd)[1]==q["sig"],"磁盘版本已变更。已保留草稿，请复制后重新打开文件")
        recheck()
        body=base64.b64decode(sys.argv[2],validate=True)
        check(len(body)<=28672 and b"\0" not in body,"内容超出编辑限制")
        body.decode("utf-8","strict")
        tmp=".codexpad-"+secrets.token_hex(16)
        t=os.open(tmp,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600,dir_fd=df)
        swapped=False
        try:
            with os.fdopen(t,"wb") as stream:
                stream.write(body)
                stream.flush()
                os.fchmod(stream.fileno(),old.st_mode&0o777)
                os.fsync(stream.fileno())
            recheck()
            os.replace(tmp,name,src_dir_fd=df,dst_dir_fd=df)
            swapped=True
            os.fsync(df)
        finally:
            if not swapped:
                try: os.unlink(tmp,dir_fd=df)
                except FileNotFoundError: pass
        os.close(fd)
        fd=os.open(name,flags,dir_fd=df)
    data,sig=read_document(fd)
    if op=="write": check(data==body,"保存后文件再次变化，请重新核对")
    reply(body=base64.b64encode(data).decode(),sig=sig)
try:
    run(json.loads(base64.b64decode(sys.argv[1])))
except UnicodeError:
    reply(error="仅能打开 UTF-8 文本文件")
except FileExistsError:
    reply(error="已存在同名文件")
except FileNotFoundError:
    reply(error="文件或目录已移动，请刷新")
except BlockingIOError:
    reply(error="文件正在被另一个进程编辑")
except PermissionError:
    reply(error="当前用户没有访问权限")
except (OSError,ValueError) as err:
    reply(error=str(err))
''';

class _Entry {
  _Entry(this.input);
  final String input;
  String? output;
}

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
  final history = <_Entry>[];
  final dir = <String>[];
  final console = TextEditingController();
  final editor = TextEditingController();
  final terminalScroll = ScrollController();
  List<dynamic> entries = [];
  int cursor = 0, pos = 0, total = 0;
  String unsent = '', error = '', gitError = '', git = '';
  bool shell = false,
      files = false,
      hidden = false,
      scanned = false,
      gitBusy = false;
  bool staged = false, readOnly = false;
  _Draft? file;
  void dispose() {
    console.dispose();
    editor.dispose();
    terminalScroll.dispose();
  }
}

class _WorkbenchState extends State<Workbench> {
  final _workspaces = <String, _Workspace>{};
  final _commandFocus = FocusNode();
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
    _commandFocus.dispose();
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
        _ => _terminal(),
      },
    );
  }

  void _scroll(_Workspace s) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && s == w && s.terminalScroll.hasClients) {
        s.terminalScroll.jumpTo(s.terminalScroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _run(_Workspace s) async {
    final input = s.console.text;
    if (input.trim().isEmpty || s.shell) return;
    if (utf8.encode(input).length > 48000) {
      _notice('命令超过输入上限');
      return;
    }
    s.console.clear();
    s.unsent = '';
    if (input.trim() == 'clear') {
      setState(() {
        s.history.clear();
        s.cursor = 0;
      });
      return;
    }
    final entry = _Entry(input);
    s.history.add(entry);
    if (s.history.length > 80) s.history.removeAt(0);
    s.cursor = s.history.length;
    s.shell = true;
    _paint(s);
    _scroll(s);
    _commandFocus.requestFocus();
    try {
      entry.output = await widget.run(input);
    } catch (e) {
      entry.output = e.toString();
    }
    var budget = 450000;
    for (final r in s.history.reversed) {
      budget -= r.input.length + (r.output?.length ?? 0);
      if (budget < 0 && r != entry) r.output = '较早的长输出已回收';
    }
    s.shell = false;
    _paint(s);
    _scroll(s);
  }

  void _move(int step) {
    if (w.history.isEmpty) return;
    if (w.cursor == w.history.length) w.unsent = w.console.text;
    w.cursor = (w.cursor + step).clamp(0, w.history.length).toInt();
    final v = w.cursor == w.history.length
        ? w.unsent
        : w.history[w.cursor].input;
    w.console.value = TextEditingValue(
      text: v,
      selection: TextSelection.collapsed(offset: v.length),
    );
  }

  Widget _terminal() {
    final s = w;
    String output() =>
        s.history.map((e) => '\$ ${e.input}\n${e.output ?? "…"}').join('\n');
    return Column(
      children: [
        _bar('Bash  ·  ${widget.cwd}', [
          _btn(
            Icons.copy_rounded,
            '复制终端记录',
            s.history.isEmpty ? null : () => _copy(output()),
          ),
          _btn(
            Icons.delete_sweep_outlined,
            '清屏',
            s.shell || s.history.isEmpty
                ? null
                : () => setState(() {
                    s.history.clear();
                    s.cursor = 0;
                  }),
          ),
        ]),
        if (s.shell) _progress,
        Expanded(
          child: s.history.isEmpty
              ? _empty(
                  Icons.terminal_rounded,
                  '在当前项目执行单次命令\n用 ↑ ↓ 浏览历史，连续操作可用 && 连接',
                )
              : ListView.builder(
                  controller: s.terminalScroll,
                  itemCount: s.history.length,
                  padding: const EdgeInsets.only(
                    left: 12,
                    right: 10,
                    top: 9,
                    bottom: 12,
                  ),
                  itemBuilder: (context, index) {
                    final row = s.history[index],
                        text = rowOutput(s.history[index]);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: SelectableText(
                                  '\$ ${row.input}',
                                  style: mono.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              _btn(
                                Icons.history,
                                '带回输入框',
                                () => _moveTo(s, index),
                              ),
                              _btn(
                                Icons.copy_outlined,
                                '复制命令与结果',
                                () => _copy(text),
                              ),
                              _btn(
                                Icons.arrow_outward_rounded,
                                '引用到对话',
                                row.output == null
                                    ? null
                                    : () => _share('终端 · ${widget.cwd}', text),
                              ),
                            ],
                          ),
                          if (row.output != null && row.output!.isNotEmpty)
                            SelectableText(
                              row.output!,
                              style: mono.copyWith(color: subdued),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: stroke)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          child: Row(
            children: [
              const SizedBox(width: 3),
              Text(
                r'$',
                style: mono.copyWith(
                  color: accent,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Focus(
                  onKeyEvent: (_, e) {
                    if (e is KeyUpEvent || s.console.value.composing.isValid)
                      return KeyEventResult.ignored;
                    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                      _move(-1);
                      return KeyEventResult.handled;
                    }
                    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
                      _move(1);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TextField(
                    controller: s.console,
                    focusNode: _commandFocus,
                    style: mono,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _run(s),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '输入命令',
                    ),
                  ),
                ),
              ),
              _btn(
                Icons.keyboard_arrow_up_rounded,
                '上一条',
                s.history.isEmpty ? null : () => _move(-1),
              ),
              _btn(
                Icons.keyboard_arrow_down_rounded,
                '下一条',
                s.cursor >= s.history.length ? null : () => _move(1),
              ),
              _btn(
                Icons.arrow_circle_right_rounded,
                '执行命令',
                s.shell ? null : () => _run(s),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String rowOutput(_Entry e) => '\$ ${e.input}\n${e.output ?? "…"}';
  void _moveTo(_Workspace s, int index) {
    _move(index - s.cursor);
    _commandFocus.requestFocus();
  }

  Future<Map<String, dynamic>> _fileAction(Map<String, dynamic> q) async {
    final body = q.remove('body') as String? ?? '';
    if (!RegExp(r'^[a-zA-Z0-9+/=]*$').hasMatch(body))
      throw const FormatException('文件编码错误');
    final arg = base64Encode(utf8.encode(jsonEncode(q)));
    final code = "python3 -I -c '$_fileCode' $arg '$body'";
    if (code.length > 50000) throw const FormatException('文件路径或内容过长');
    final raw = await widget.run(code);
    final a = raw.lastIndexOf('CPFILES1:'), b = raw.lastIndexOf(':END');
    if (a < 0 || b <= a)
      throw FormatException('未收到完整结果，请刷新核对。${raw.length < 320 ? raw : ""}');
    final v = jsonDecode(raw.substring(a + 9, b)) as Map<String, dynamic>;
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
      _notice('编辑保存上限为 28 KiB，草稿已保留');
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
                  ? "超过 28 KiB，仅供查看"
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
