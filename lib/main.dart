import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'browser.dart';
import 'codex.dart';
import 'workbench.dart';
import 'profile.dart';
import 'terminal.dart';
import 'reply.dart';
import 'diagnostics.dart';

const host = MethodChannel('pad/runtime');
const phone = MethodChannel('pad/device');
const accent = Color(0xff148464);
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PadApp());
}

class PadApp extends StatefulWidget {
  const PadApp({super.key});
  @override
  State<PadApp> createState() => _PadState();
}

class _PadState extends State<PadApp> {
  ThemeMode theme = ThemeMode.system;
  ThemeData design(bool dark) {
    final base = dark ? const Color(0xff202121) : Colors.white;
    return ThemeData(
      useMaterial3: true,
      brightness: dark ? Brightness.dark : Brightness.light,
      colorScheme: ColorScheme.fromSeed(
        seedColor: accent,
        brightness: dark ? Brightness.dark : Brightness.light,
        surface: base,
      ),
      scaffoldBackgroundColor: base,
      dividerColor: dark ? Colors.white12 : const Color(0xffe9e9e9),
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.compact,
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(iconSize: WidgetStatePropertyAll(19)),
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 450),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Codex Pad',
    theme: design(false),
    darkTheme: design(true),
    themeMode: theme,
    home: Shell(theme: theme, changeTheme: (m) => setState(() => theme = m)),
  );
}

class Shell extends StatefulWidget {
  final ThemeMode theme;
  final ValueChanged<ThemeMode> changeTheme;
  const Shell({super.key, required this.theme, required this.changeTheme});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final input = TextEditingController(),
      focus = FocusNode(),
      feed = ScrollController();
  late final CodexClient cx;
  final shellTabs = ShellTabs();
  final bench = GlobalKey<WorkbenchState>();
  ModelProfile profile = const ModelProfile();
  String officialModel = '';
  bool switching = false;
  bool side = true,
      connecting = false,
      fullscreen = false,
      deviceEnabled = false;
  String panel = '',
      phase = '未连接',
      health = '',
      failure = '',
      device = '未开启',
      filter = '';
  String? activeTitle;
  final projects = <String>['/workspace'];
  double width = 486;
  bool get dark => Theme.of(context).brightness == Brightness.dark;
  Color get fg => dark ? const Color(0xfff0f0ef) : const Color(0xff1d1e20);
  Color get muted => dark ? const Color(0xffa1a4a9) : const Color(0xff6c7076);
  Color get subtle => dark ? const Color(0xff191a1b) : const Color(0xfff7f7f8);
  Color get hair => Theme.of(context).dividerColor;
  Color get picked => dark ? const Color(0xff303233) : const Color(0xffebebed);
  bool get wide => MediaQuery.sizeOf(context).width >= 940;
  bool get small => MediaQuery.sizeOf(context).width < 680;
  String get project => cx.cwd == '/workspace' ? '工作区' : cx.cwd.split('/').last;
  static const tools = <String, (String, IconData)>{
    'browser': ('浏览器', Icons.language),
    'terminal': ('终端', Icons.terminal),
    'files': ('文件', Icons.folder_open_outlined),
    'git': ('Git', Icons.account_tree_outlined),
    'diff': ('更改', Icons.difference_outlined),
    'phone': ('设备', Icons.tablet_android_outlined),
  };
  bool _layoutInitialized = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_layoutInitialized && MediaQuery.sizeOf(context).width > 0) {
      side = wide;
      _layoutInitialized = true;
    }
  }

  @override
  void initState() {
    super.initState();
    cx = CodexClient(
      sendLine: (s) async {
        await host.invokeMethod('send', s);
      },
      browserTool: browserTool,
      previewTool: (action, _) => _preview(action, fromAgent: true),
      runShell: (cwd, command) async =>
          await host.invokeMethod<String>('agentRun', {
            'cwd': cwd,
            'command': command,
          }) ??
          '',
      deviceTool: (action, args) async {
        if (!deviceEnabled ||
            !{
              'apps',
              'launch',
              'observe',
              'tap',
              'type',
              'back',
              'status',
            }.contains(action)) {
          throw StateError('当前没有设备操作授权，请在设备面板开启。');
        }
        return await phone.invokeMethod<String>(action, args) ?? '无回执';
      },
    )..addListener(changed);
    host.setMethodCallHandler((c) async {
      if (!mounted) return;
      switch (c.method) {
        case 'line':
          cx.receive(c.arguments as String);
          break;
        case 'stage':
          setState(() => phase = c.arguments as String);
          break;
        case 'lost':
          cx.disconnected();
          setState(() {
            phase = '连接已断开';
            connecting = false;
            failure = '服务已结束，请重新连接并核对任务结果。';
          });
          break;
      }
    });
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final p =
          jsonDecode(await host.invokeMethod<String>('load') ?? '{}') as Map;
      if (!mounted) return;
      if (p['theme'] != null)
        widget.changeTheme(ThemeMode.values.byName(p['theme']));
      for (final x in (p['projects'] ?? [])) {
        if (x is String && x.startsWith('/workspace/') && !projects.contains(x))
          projects.add(x);
      }
      if (projects.contains(p['cwd'])) cx.cwd = p['cwd'];
      profile = await ModelProfile.read();
      cx.chatAdapter = profile.enabled && profile.mode == "chat";
      if (!mounted) return;
      officialModel = p['model'] ?? '';
      cx.model = profile.enabled ? profile.model : officialModel;
      cx.effort = p['effort'] ?? '';
      setState(() {});
      if (p['auto'] == true) unawaited(connect());
    } catch (_) {}
  }

  void save({bool? auto, ThemeMode? theme}) {
    unawaited(
      host.invokeMethod(
        'save',
        jsonEncode({
          'projects': projects,
          'theme': (theme ?? widget.theme).name,
          'model': profile.enabled ? officialModel : cx.model,
          'effort': cx.effort,
          'cwd': cx.cwd,
          'auto': auto ?? cx.ready,
        }),
      ),
    );
  }

  @override
  void dispose() {
    host.setMethodCallHandler(null);
    shellTabs.dispose();
    cx.dispose();
    focus.dispose();
    input.dispose();
    feed.dispose();
    super.dispose();
  }

  void changed() {
    if (!mounted) return;
    if (!cx.ready && _previewURL != null) {
      final url = _previewURL!;
      _previewURL = null;
      _previewCwd = null;
      unawaited(dismissProjectPreview(url).catchError((_) {}));
    }
    final stick = !feed.hasClients || feed.position.extentAfter < 120;
    setState(() {});
    if (stick) bottom();
  }

  void bottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (feed.hasClients) feed.jumpTo(feed.position.maxScrollExtent);
  });
  void toast(String msg) {
    if (mounted)
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg),
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
          ),
        );
  }

  String error(Object e) =>
      e is PlatformException ? e.message ?? e.code : e.toString();
  Future<void> connect() async {
    if (connecting || cx.ready) return;
    setState(() {
      phase = '正在连接';
      connecting = true;
      failure = '';
    });
    try {
      profile = await ModelProfile.read();
      cx.chatAdapter = profile.enabled && profile.mode == "chat";
      if (profile.enabled) cx.model = profile.model;
      final h = await host.invokeMethod<String>('start');
      if (!mounted) return;
      health = h ?? '';
      await cx.initialize();
      if (!cx.ready) throw StateError('App Server 未完成握手，请重试。');
      phase = 'Ubuntu · 本地';
      save(auto: true);
    } catch (e) {
      failure = error(e);
      phase = '未连接';
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  Future<void> disconnect() async {
    if (cx.busy) {
      toast('请先停止当前任务');
      return;
    }
    if (shellTabs.live > 0) {
      final stop = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('断开 Ubuntu？'),
          content: Text('当前有 ${shellTabs.live} 个终端，其进程将一起结束。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('断开'),
            ),
          ],
        ),
      );
      if (stop != true || !mounted) return;
    }
    shellTabs.endAll();
    await pauseBrowser();
    await revoke();
    await host.invokeMethod('close');
    cx.disconnected();
    save(auto: false);
    if (mounted)
      setState(() {
        phase = '已断开';
        failure = '';
        health = '';
      });
  }

  Future<String> run(String cmd) async =>
      await host.invokeMethod<String>('run', {'cwd': cx.cwd, 'command': cmd}) ??
      '';
  void quote(String text) {
    if (panel.isNotEmpty && (!wide || fullscreen)) setPanel('');
    input.text = '${input.text}${input.text.isEmpty ? "" : "\n"}$text\n';
    input.selection = TextSelection.collapsed(offset: input.text.length);
    focus.requestFocus();
  }

  Future<void> revoke() async {
    if (deviceEnabled) {
      deviceEnabled = false;
      try {
        await phone.invokeMethod('stop');
      } catch (_) {}
    }
  }

  Future<void> newChat([String? path]) async {
    if (cx.busy || cx.approval != null) {
      toast('请先处理当前任务');
      return;
    }
    await pauseBrowser();
    await revoke();
    cx.newChat();
    activeTitle = null;
    if (path != null) cx.cwd = path;
    input.clear();
    save();
    if (mounted)
      setState(() {
        if (!wide) side = false;
        fullscreen = false;
      });
  }

  Future<void> resume(Map<String, dynamic> t) async {
    if (cx.busy || cx.approval != null) {
      toast('请先处理当前任务');
      return;
    }
    await pauseBrowser();
    await revoke();
    final w = t['cwd'] ?? '';
    if (w == '/workspace' || w.startsWith('/workspace/')) cx.cwd = w;
    activeTitle = t['title'];
    input.clear();
    if (!wide) side = false;
    fullscreen = false;
    await cx.resume(t['id']);
    bottom();
  }

  String? _previewURL, _previewCwd;
  bool _previewBusy = false;

  Future<String> _preview(String action, {bool fromAgent = false}) async {
    final cwd = cx.cwd;
    if (_previewBusy) throw StateError('预览操作尚未完成。');
    if (!cx.ready || (fromAgent && !cx.busy)) throw StateError('当前会话不可用。');
    if (action == 'open' &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
      throw StateError('请回到应用前台再预览。');
    final session = cx.threadId;
    bool current() =>
        mounted &&
        cx.ready &&
        cx.cwd == cwd &&
        (!fromAgent || (cx.busy && cx.threadId == session));
    final args = {'cwd': cwd, 'action': action};
    setState(() => _previewBusy = true);
    try {
      if (action == 'check') {
        if (_previewCwd != cwd || _previewURL == null)
          throw StateError('请先打开当前项目的本地预览。');
        final checked = await checkProjectPreview();
        if (!current()) throw StateError('当前项目或任务已切换。');
        return formatPreviewCheck(checked);
      }
      final result = await host.invokeMapMethod('preview', args);
      if (action == 'status')
        return result?['running'] == true ? '当前项目的本地预览正在运行。' : '当前项目没有运行中的预览。';
      if (action == 'stop') {
        if (_previewURL != null && _previewCwd == cwd) {
          final old = _previewURL!;
          _previewCwd = null;
          _previewURL = null;
          await dismissProjectPreview(old);
        }
        return '当前项目的本地预览已停止。';
      }
      final url = result?['url'] as String?;
      if (url == null) throw StateError('本地服务没有返回预览地址');
      try {
        if (!current()) throw StateError('当前项目或任务已切换。');
        _previewURL = url;
        _previewCwd = cwd;
        setPanel('browser');
        final loaded = await openProjectPreview(
          url,
          () => current() && panel == 'browser',
        );
        final scriptError = (loaded['scriptError'] ?? '').toString().trim();
        if (scriptError.isNotEmpty)
          return '已在内置浏览器中打开 public/index.html，页面已加载，但检测到脚本错误：$scriptError';
        return '已在内置浏览器中打开 public/index.html，页面已加载。只开放本地预览，未授权读取网页或操作其他标签页。';
      } catch (_) {
        try {
          await host.invokeMethod('preview', {'cwd': cwd, 'action': 'stop'});
        } catch (_) {}
        try {
          await dismissProjectPreview(url);
        } catch (_) {}
        _previewURL = null;
        _previewCwd = null;
        rethrow;
      }
    } finally {
      if (mounted) setState(() => _previewBusy = false);
    }
  }

  Future<void> _manualPreview(String action) async {
    try {
      toast(await _preview(action));
    } catch (e) {
      toast(error(e));
    }
  }

  void setPanel(String name) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (panel == 'browser' && name != 'browser') unawaited(pauseBrowser());
    setState(() {
      if (!wide) side = false;
      panel = name;
      fullscreen = false;
      if (name == 'phone') unawaited(deviceAction('status'));
    });
  }

  Future<void> deviceAction(String op) async {
    try {
      final r = await phone.invokeMethod<String>(op);
      device = await phone.invokeMethod<String>('status') ?? '未开启';
      if (op == 'start') deviceEnabled = true;
      if (op == 'stop') deviceEnabled = false;
      if (op != 'status' && r != null) toast(r);
      if (mounted) setState(() {});
    } catch (e) {
      toast(error(e));
    }
  }

  Future<void> send() async {
    final v = input.text.trim();
    if (v.isEmpty || switching) return;
    if (!cx.ready) {
      await connect();
      if (!cx.ready) return;
    }
    if (!profile.enabled && cx.account == '未登录') {
      if (mounted) settings();
      return;
    }
    input.clear();
    activeTitle ??= v.split('\n').first;
    unawaited(cx.send(v));
    bottom();
  }

  Widget ico(
    IconData icon,
    String label,
    VoidCallback? f, {
    bool on = false,
    double size = 19,
  }) => IconButton(
    onPressed: f,
    tooltip: label,
    style: IconButton.styleFrom(
      backgroundColor: on ? picked : null,
      foregroundColor: on ? fg : muted,
      minimumSize: const Size(34, 34),
      padding: const EdgeInsets.all(7),
    ),
    icon: Icon(icon, size: size),
  );
  Widget line() => Divider(height: 1, color: hair);
  Widget sep() => VerticalDivider(width: 1, color: hair);
  Widget label(
    String s, {
    double size = 13,
    Color? color,
    FontWeight? weight,
  }) => Text(
    s,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(fontSize: size, color: color ?? fg, fontWeight: weight),
  );
  Widget nav(
    IconData icon,
    String name,
    VoidCallback action, {
    bool chosen = false,
    Widget? suffix,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 1),
    child: Material(
      color: chosen ? picked : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: action,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 11),
          child: Row(
            children: [
              Icon(icon, size: 17, color: fg),
              const SizedBox(width: 11),
              Expanded(child: label(name, size: 14)),
              ?suffix,
            ],
          ),
        ),
      ),
    ),
  );
  Widget badge() => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: cx.ready
          ? accent
          : connecting
          ? Colors.orange
          : muted,
    ),
  );
  Future<void> createProject() async {
    if (!cx.ready) {
      await connect();
      if (!cx.ready) return;
    }
    if (!mounted) return;
    final name = TextEditingController();
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建项目'),
        content: TextField(
          controller: name,
          autofocus: true,
          decoration: const InputDecoration(
            prefixText: '/workspace/',
            hintText: '项目名称',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name.text),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (r == null) return;
    final v = r.trim();
    if (!RegExp(r'^[\u4e00-\u9fff\w-][\u4e00-\u9fff\w. -]{0,55}$')
        .hasMatch(v)) {
      toast('请输入 1–56 位中文、英文、数字或短横线');
      return;
    }
    try {
      final p = '/workspace/$v';
      final out = await run(
        "test ! -e '$p' && mkdir -- '$p' && git -C '$p' init -q -b main && echo OK",
      );
      if (out.trim() != 'OK') {
        toast('项目已存在或创建失败，$out');
        return;
      }
      projects.add(p);
      await newChat(p);
    } catch (e) {
      toast(error(e));
    }
  }

  Widget rail() => Container(
    width: 224,
    color: subtle,
    padding: const EdgeInsets.fromLTRB(10, 7, 10, 9),
    child: Column(
      children: [
        Row(
          children: [
            const SizedBox(width: 9),
            brand(25),
            const SizedBox(width: 10),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: label('Codex Pad', size: 16, weight: FontWeight.w600),
              ),
            ),
            ico(
              Icons.view_sidebar_outlined,
              '收起侧栏',
              () => setState(() => side = false),
            ),
          ],
        ),
        const SizedBox(height: 12),
        nav(Icons.edit_square, '新对话', newChat),
        nav(Icons.search_rounded, '搜索对话', search),
        nav(
          Icons.language,
          '浏览器',
          () => setPanel(panel == 'browser' ? '' : 'browser'),
          chosen: panel == 'browser',
        ),
        const SizedBox(height: 12),
        line(),
        const SizedBox(height: 9),
        Padding(
          padding: const EdgeInsets.only(left: 10),
          child: Row(
            children: [
              label('项目', size: 12, color: muted),
              const Spacer(),
              ico(
                Icons.create_new_folder_outlined,
                '创建项目',
                createProject,
                size: 17,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              for (final path in projects) ...[
                nav(
                  path == cx.cwd ? Icons.folder_open : Icons.folder_outlined,
                  path == '/workspace' ? '工作区' : path.split('/').last,
                  () => newChat(path),
                  chosen: path == cx.cwd && cx.threadId == null,
                  suffix: Icon(Icons.add_rounded, size: 15, color: muted),
                ),
                for (final t in cx.threads.where((x) => x['cwd'] == path))
                  thread(t),
              ],
              for (final t in cx.threads.where(
                (x) => !projects.contains(x['cwd']),
              ))
                thread(t),
            ],
          ),
        ),
        line(),
        const SizedBox(height: 5),
        nav(Icons.settings_outlined, '设置', settings),
        InkWell(
          onTap: settings,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                badge(),
                const SizedBox(width: 9),
                Expanded(child: label(phase, color: muted, size: 12)),
                Icon(Icons.unfold_more, size: 15, color: muted),
              ],
            ),
          ),
        ),
      ],
    ),
  );
  Widget thread(Map<String, dynamic> t) => Padding(
    padding: const EdgeInsets.only(left: 16),
    child: nav(
      Icons.chat_bubble_outline_rounded,
      t['title'] ?? '新对话',
      () => resume(t),
      chosen: t['id'] == cx.threadId,
    ),
  );
  Widget brand(double side) => Container(
    width: side,
    height: side,
    decoration: BoxDecoration(
      color: const Color(0xff202423),
      borderRadius: BorderRadius.circular(side * .28),
    ),
    child: Center(
      child: Text(
        '>_',
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: side * .51,
          fontWeight: FontWeight.w700,
          letterSpacing: -1,
          color: Colors.white,
        ),
      ),
    ),
  );
  void search() {
    String query = '';
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: TextField(
            autofocus: true,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: '搜索对话',
            ),
            onChanged: (v) => update(() => query = v),
          ),
          content: SizedBox(
            width: 420,
            height: 280,
            child: cx.threads.isEmpty
                ? const Center(child: Text('暂无历史对话'))
                : ListView(
                    children: [
                      for (final t in cx.threads.where(
                        (x) => x['title'].toString().toLowerCase().contains(
                          query.toLowerCase(),
                        ),
                      ))
                        ListTile(
                          title: Text(
                            t['title'],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(t['cwd']),
                          onTap: () {
                            Navigator.pop(ctx);
                            resume(t);
                          },
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Future<void> accountAction(BuildContext ctx) async {
    final add = cx.account == '未登录';
    final value = await showDialog<String>(
      context: ctx,
      builder: (d) => add
          ? const KeyDialog()
          : AlertDialog(
              title: const Text('退出当前账户？'),
              content: const Text('将在这台平板上退出 Codex。项目和本地会话记录会保留。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(d),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(d, 'logout'),
                  child: const Text('退出账户'),
                ),
              ],
            ),
    );
    if (value == null || value.isEmpty || !mounted || !cx.ready || cx.busy)
      return;
    if (add && cx.account == '未登录') {
      await cx.loginKey(value);
    } else if (!add && value == 'logout') {
      await revoke();
      await pauseBrowser();
      try {
        await cx.logout();
        activeTitle = null;
      } catch (_) {
        if (ctx.mounted) {
          Navigator.pop(ctx);
          toast('无法确认退出结果，请检查账户状态');
        }
      }
    }
  }

  Future<void> selectProvider() async {
    if (cx.busy ||
        cx.loggingIn ||
        cx.loginCode != null ||
        connecting ||
        switching) {
      toast('请先结束任务或取消正在进行的登录');
      return;
    }
    final next = await showDialog<ModelProfile>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ProfileDialog(value: profile, connected: cx.ready),
    );
    if (!mounted || next == null) return;
    switching = true;
    try {
      if (!profile.enabled) officialModel = cx.model;
      await pauseBrowser();
      await revoke();
      if (cx.ready) await host.invokeMethod('close');
      if (!mounted) return;
      cx.disconnected();
      cx.threads = [];
      cx.newChat();
      setState(() {
        profile = next;
        cx.chatAdapter = profile.enabled && profile.mode == "chat";
        activeTitle = null;
        cx.model = profile.enabled ? profile.model : officialModel;
        cx.effort = '';
      });
      await connect();
      if (mounted && cx.ready) toast('当前服务 · ${profile.host}，已打开新会话');
    } catch (e) {
      toast(error(e));
    } finally {
      switching = false;
    }
  }

  void settings() {
    showDialog(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: cx,
        builder: (ctx, _) => StatefulBuilder(
          builder: (ctx, up) => AlertDialog(
            title: Row(
              children: [
                brand(32),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Codex Pad',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 20),
                  ),
                ),
                label('0.2.2', color: muted),
                ico(Icons.close, '关闭', () => Navigator.pop(ctx)),
              ],
            ),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: badge(),
                      title: Text(cx.ready ? '独立 Ubuntu 26.04' : phase),
                      subtitle: Text(
                        cx.ready
                            ? '本地 App Server · ARM64'
                            : '首次初始化约需 1 GB 空间和 KernelSU 授权',
                      ),
                      trailing: OutlinedButton(
                        onPressed: connecting || cx.busy
                            ? null
                            : () async {
                                final job = cx.ready ? disconnect() : connect();
                                up(() {});
                                await job;
                                if (ctx.mounted) up(() {});
                              },
                        child: Text(
                          cx.ready
                              ? '断开'
                              : connecting
                              ? '连接中'
                              : '连接',
                        ),
                      ),
                    ),
                    if (failure.isNotEmpty)
                      Text(
                        failure,
                        style: const TextStyle(color: Colors.deepOrange),
                      ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.cloud_outlined),
                      title: const Text('模型服务'),
                      subtitle: Text(
                        profile.enabled
                            ? '${profile.name} · ${profile.host}\n${profile.model}'
                            : 'OpenAI 官方 · 可配置 Chat 或 Responses',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      enabled:
                          !cx.busy &&
                          !cx.loggingIn &&
                          cx.loginCode == null &&
                          !connecting,
                      onTap: () {
                        Navigator.pop(ctx);
                        selectProvider();
                      },
                    ),
                    if (cx.ready)
                      ListTile(
                        leading: const Icon(Icons.fact_check_outlined),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('离线自检'),
                        subtitle: const Text('无需登录，验证命令审批与执行'),
                        enabled: !cx.busy,
                        onTap: cx.busy
                            ? null
                            : () => showDialog<void>(
                                context: ctx,
                                builder: (_) => const DiagnosticsDialog(),
                              ),
                        trailing: const Icon(Icons.chevron_right),
                      ),
                    if (health.isNotEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(13),
                        decoration: BoxDecoration(
                          color: subtle,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: SelectableText(
                          health,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    line(),
                    if (!profile.enabled) ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('ChatGPT 账户'),
                        subtitle: Text(cx.account),
                        trailing: TextButton(
                          onPressed:
                              cx.ready && !cx.loggingIn && cx.loginCode == null
                              ? () async {
                                  if (cx.account == '未登录') {
                                    await cx.login();
                                  } else {
                                    await cx.refresh();
                                  }
                                }
                              : null,
                          child: Text(
                            cx.loggingIn
                                ? '正在获取…'
                                : cx.account == '未登录'
                                ? '设备码登录'
                                : '刷新',
                          ),
                        ),
                      ),
                      if (cx.ready && cx.loginCode == null)
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton.icon(
                              onPressed: cx.loggingIn || cx.busy
                                  ? null
                                  : () => accountAction(ctx),
                              icon: Icon(
                                cx.account == '未登录' ? Icons.key : Icons.logout,
                                size: 16,
                              ),
                              label: Text(
                                cx.account == '未登录'
                                    ? '使用 OpenAI API 密钥'
                                    : '退出账户',
                              ),
                            ),
                            if (cx.account == '未登录')
                              TextButton(
                                onPressed: cx.loggingIn ? null : cx.refresh,
                                child: const Text('刷新账户'),
                              ),
                          ],
                        ),
                      if (cx.loginError != null && cx.account == '未登录')
                        SelectableText(
                          cx.loginError!,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.deepOrange,
                          ),
                        ),
                      if (cx.loginCode != null) ...[
                        const Text('请在系统浏览器中登录并输入设备码，完成后返回。'),
                        SelectableText(
                          cx.loginCode!,
                          style: const TextStyle(
                            fontSize: 24,
                            fontFamily: 'monospace',
                          ),
                        ),
                        SelectableText(cx.loginUrl ?? ''),
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: () async {
                                try {
                                  await host.invokeMethod('url', cx.loginUrl);
                                } catch (e) {
                                  toast(error(e));
                                }
                              },
                              child: const Text('打开登录页'),
                            ),
                            TextButton(
                              onPressed: cx.cancelLogin,
                              child: const Text('取消登录'),
                            ),
                          ],
                        ),
                      ],
                    ],
                    line(),
                    const SizedBox(height: 16),
                    label('外观', weight: FontWeight.w600),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final m in ThemeMode.values)
                          ChoiceChip(
                            label: Text(['跟随系统', '浅色', '深色'][m.index]),
                            selected: widget.theme == m,
                            onSelected: (_) {
                              widget.changeTheme(m);
                              save(theme: m);
                              Navigator.pop(ctx);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    line(),
                    const SizedBox(height: 14),
                    label('执行权限', weight: FontWeight.w600),
                    const SizedBox(height: 8),
                    Text(
                      '此设备使用兼容模式。Agent 的 Bash 命令逐条审批，可修改工作区，执行时隔离网络和登录目录。手动终端可联网，能访问个人目录。网页和设备需要另行授权。',
                      style: TextStyle(
                        color: muted,
                        height: 1.55,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Linux 数据独立存放在 /data/local/dev.codexpad.app。卸载应用不会自动删除这些数据。',
                      style: TextStyle(color: muted, fontSize: 12),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        showLicensePage(
                          context: context,
                          applicationName: 'Codex Pad',
                          applicationVersion: '0.2.2',
                        );
                      },
                      child: const Text('开源许可'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget top() => SizedBox(
    height: 54,
    child: Row(
      children: [
        const SizedBox(width: 8),
        if (!side || !wide)
          ico(
            Icons.view_sidebar_outlined,
            '项目和对话',
            () => setState(() => side = !side),
          ),
        const SizedBox(width: 8),
        Expanded(
          child: label(activeTitle ?? '新对话', size: 15, weight: FontWeight.w600),
        ),
        if (cx.busy)
          const SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        if (!small)
          for (final t in [
            'browser',
            'terminal',
            'files',
            'git',
            'diff',
            'phone',
          ])
            ico(
              tools[t]!.$2,
              tools[t]!.$1,
              () => setPanel(panel == t ? '' : t),
              on: panel == t,
            ),
        if (small)
          PopupMenuButton<String>(
            icon: const Icon(Icons.dashboard_outlined),
            onSelected: setPanel,
            itemBuilder: (_) => [
              for (final t in tools.entries)
                PopupMenuItem(value: t.key, child: Text(t.value.$1)),
            ],
          ),
        ico(Icons.tune, '设置', settings),
        const SizedBox(width: 8),
      ],
    ),
  );
  Widget home() => LayoutBuilder(
    builder: (ctx, box) => SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 730),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 14),
                brand(49),
                const SizedBox(height: 17),
                Text(
                  '今天要做什么？',
                  style: TextStyle(
                    color: fg,
                    fontSize: 26,
                    letterSpacing: -.7,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 9),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: createProject,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.folder_open, color: muted, size: 18),
                        const SizedBox(width: 6),
                        Flexible(child: label(project, color: muted, size: 14)),
                        Icon(Icons.expand_more, size: 17, color: muted),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                if (box.maxWidth > 545) composer() else const SizedBox.shrink(),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final p in [
                      (Icons.code, '了解项目', '请阅读当前项目的目录和说明，解释入口、架构以及如何运行测试。'),
                      (
                        Icons.bug_report_outlined,
                        '排查问题',
                        '请先运行现有测试并定位失败原因，给出修复方案。',
                      ),
                      (Icons.language, '浏览网页', '请先查看我授权的浏览器页面，提取关键内容并附上来源。'),
                    ])
                      TextButton.icon(
                        style: TextButton.styleFrom(foregroundColor: muted),
                        onPressed: () {
                          if (p.$2 == '浏览网页') setPanel('browser');
                          quote(p.$3);
                        },
                        icon: Icon(p.$1, size: 17),
                        label: Text(p.$2),
                      ),
                  ],
                ),
                const SizedBox(height: 22),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  Widget composer() => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).scaffoldBackgroundColor,
      borderRadius: BorderRadius.circular(21),
      border: Border.all(
        color: dark ? Colors.white24 : const Color(0xffd9dadd),
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.12 : 0.052),
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(11, 7, 10, 9),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Focus(
            onKeyEvent: (_, e) {
              if (e is KeyDownEvent &&
                  e.logicalKey == LogicalKeyboardKey.enter &&
                  !HardwareKeyboard.instance.isShiftPressed &&
                  !input.value.composing.isValid) {
                send();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: TextField(
              controller: input,
              focusNode: focus,
              minLines: 2,
              maxLines: 5,
              style: const TextStyle(fontSize: 15, height: 1.5),
              decoration: InputDecoration(
                hintText: cx.busy ? '向当前任务追加说明…' : '向 Codex 发送消息',
                hintStyle: TextStyle(color: muted),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.all(10),
              ),
            ),
          ),
          Row(
            children: [
              PopupMenuButton<String>(
                tooltip: '添加上下文',
                onSelected: setPanel,
                icon: Icon(Icons.add, color: fg, size: 21),
                itemBuilder: (_) => [
                  for (final t in ['files', 'browser', 'terminal', 'phone'])
                    PopupMenuItem(value: t, child: Text(tools[t]!.$1)),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (profile.enabled)
                        InkWell(
                          onTap: selectProvider,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 190),
                            child: menuText(profile.model),
                          ),
                        )
                      else
                        PopupMenuButton<String>(
                          tooltip: '模型',
                          onSelected: (s) {
                            setState(() => cx.model = s);
                            save();
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(value: '', child: Text('默认模型')),
                            for (final m in cx.models)
                              PopupMenuItem(value: m, child: Text(m)),
                          ],
                          child: menuText(cx.model.isEmpty ? '默认模型' : cx.model),
                        ),
                      PopupMenuButton<String>(
                        tooltip: '推理强度',
                        onSelected: (s) {
                          setState(() => cx.effort = s);
                          save();
                        },
                        itemBuilder: (_) => [
                          for (final e in effort.entries)
                            PopupMenuItem(value: e.key, child: Text(e.value)),
                        ],
                        child: menuText(effort[cx.effort] ?? '推理'),
                      ),
                      ico(
                        Icons.shield_outlined,
                        '工作区命令 · 逐次审批',
                        settings,
                        size: 17,
                      ),
                    ],
                  ),
                ),
              ),
              if (cx.busy) ico(Icons.stop_circle_outlined, '中断任务', cx.stop),
              ValueListenableBuilder(
                valueListenable: input,
                builder: (_, v, __) => IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: fg,
                    foregroundColor: subtle,
                    minimumSize: const Size(35, 35),
                  ),
                  onPressed: v.text.trim().isEmpty ? null : send,
                  icon: const Icon(Icons.arrow_upward_rounded),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  static const effort = {
    '': '自动推理',
    'low': '低',
    'medium': '中',
    'high': '高',
    'xhigh': '极高',
  };
  Widget menuText(String t) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
    child: Row(
      children: [
        if (profile.enabled && t == profile.model)
          Flexible(child: label(t, color: muted))
        else
          label(t, color: muted),
        Icon(Icons.keyboard_arrow_down, color: muted, size: 16),
      ],
    ),
  );
  Widget chat() => LayoutBuilder(
    builder: (ctx, box) {
      final empty = cx.messages.isEmpty;
      final buttons = empty && box.maxWidth > 545;
      return Column(
        children: [
          if (failure.isNotEmpty)
            Container(
              color: Colors.orange.withValues(alpha: .09),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      failure,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  TextButton(onPressed: connect, child: const Text('重试')),
                ],
              ),
            ),
          Expanded(
            child: empty
                ? home()
                : ListView.builder(
                    controller: feed,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 15,
                    ),
                    itemCount: cx.messages.length,
                    itemBuilder: (_, i) => message(cx.messages[i]),
                  ),
          ),
          if (cx.approval != null)
            Container(
              color: subtle,
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: (MediaQuery.sizeOf(context).height * .26)
                          .clamp(80.0, 220.0),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(cx.approval!),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => cx.answer(false),
                        child: const Text('拒绝'),
                      ),
                      FilledButton(
                        onPressed: () => cx.answer(true),
                        child: const Text('允许一次'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (!buttons)
            Padding(
              padding: const EdgeInsets.fromLTRB(15, 5, 15, 7),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 840),
                child: composer(),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Row(
              children: [
                badge(),
                const SizedBox(width: 7),
                Expanded(child: label(phase, color: muted, size: 12)),
                if (!cx.ready && !connecting)
                  TextButton(onPressed: connect, child: const Text('连接环境')),
                if (cx.ready)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth * .38),
                    child: TextButton(
                      onPressed: settings,
                      child: label(
                        profile.enabled
                            ? profile.host
                            : cx.account == '未登录'
                            ? '登录 ChatGPT'
                            : '账户已连接',
                        color: accent,
                        size: 12,
                      ),
                    ),
                  ),
                if (box.maxWidth > 450) ...[
                  Icon(Icons.folder_outlined, size: 15, color: muted),
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: label(cx.cwd, color: muted, size: 12),
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    },
  );
  Widget message(Map<String, dynamic> m) {
    final user = m['role'] == 'user',
        tool = m['role'] == 'tool',
        fail = m['role'] == 'error';
    final s = m['text'].toString();
    return Center(
      child: Container(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        constraints: const BoxConstraints(maxWidth: 820),
        margin: const EdgeInsets.only(bottom: 13),
        child: tool
            ? ExpansionTile(
                tilePadding: EdgeInsets.zero,
                dense: true,
                shape: const Border(),
                leading: Icon(Icons.terminal, size: 18, color: muted),
                title: label(s.split('\n').first, color: muted),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SelectableText(
                      s,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              )
            : Container(
                padding: EdgeInsets.symmetric(
                  horizontal: user ? 17 : 4,
                  vertical: user ? 12 : 5,
                ),
                decoration: BoxDecoration(
                  color: user ? picked : Colors.transparent,
                  borderRadius: BorderRadius.circular(17),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (m['role'] == 'assistant')
                      AgentReply(text: s)
                    else
                      SelectableText(
                        s,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.6,
                          color: fail
                              ? Colors.deepOrange
                              : m['role'] == 'system'
                              ? muted
                              : fg,
                        ),
                      ),
                    if (!user && !cx.busy)
                      ico(Icons.copy_outlined, '复制', () {
                        Clipboard.setData(ClipboardData(text: s));
                        toast('已复制');
                      }, size: 15),
                  ],
                ),
              ),
      ),
    );
  }

  Widget companion() {
    final isWork = ['terminal', 'files', 'git'].contains(panel);
    return Column(
      children: [
        SizedBox(
          height: 49,
          child: Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final item in tools.entries)
                        ico(
                          item.value.$2,
                          item.value.$1,
                          () => setPanel(item.key),
                          on: panel == item.key,
                        ),
                    ],
                  ),
                ),
              ),
              if (cx.ready && (panel == 'files' || panel == 'browser')) ...[
                if (_previewBusy)
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else ...[
                  ico(
                    Icons.play_circle_outline,
                    '预览项目 public/index.html',
                    () => _manualPreview('open'),
                    size: 19,
                  ),
                  if (_previewCwd == cx.cwd && _previewURL != null)
                    ico(
                      Icons.stop_circle_outlined,
                      '停止项目预览',
                      () => _manualPreview('stop'),
                      size: 19,
                    ),
                  if (_previewCwd == cx.cwd && _previewURL != null)
                    ico(
                      Icons.fact_check_outlined,
                      '验收当前预览交互',
                      () => _manualPreview('check'),
                      size: 19,
                    ),
                ],
              ],
              if (wide)
                ico(
                  fullscreen ? Icons.close_fullscreen : Icons.open_in_full,
                  '切换大小',
                  () => setState(() => fullscreen = !fullscreen),
                  size: 16,
                ),
              ico(Icons.close, '关闭面板', () => setPanel('')),
              const SizedBox(width: 6),
            ],
          ),
        ),
        line(),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (cx.ready && panel == 'terminal')
                TerminalPane(tabs: shellTabs, cwd: cx.cwd, onQuote: quote),
              Offstage(
                key: const ValueKey('workbench'),
                offstage: !cx.ready || !isWork || panel == 'terminal',
                child: Workbench(
                  key: bench,
                  mode: (cx.ready && isWork) ? panel : 'hidden',
                  cwd: cx.cwd,
                  onPanel: setPanel,
                  onRun: (where, cmd, title) async {
                    if (!cx.ready || cx.cwd != where) return;
                    await shellTabs.create(where, command: cmd, title: title);
                    if (mounted && cx.cwd == where) setPanel('terminal');
                  },
                  onQuote: quote,
                ),
              ),
              if (panel == 'browser') BrowserPane(onQuote: quote),
              if (!cx.ready && isWork)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.developer_board_outlined, size: 32),
                        const SizedBox(height: 14),
                        Text(
                          failure.isEmpty ? '连接独立 Ubuntu 后使用工作区。' : failure,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 15),
                        FilledButton(
                          onPressed: connecting ? null : connect,
                          child: Text(connecting ? '连接中' : '连接环境'),
                        ),
                      ],
                    ),
                  ),
                ),
              if (panel == 'diff')
                cx.diff.isEmpty
                    ? Center(child: label('当前任务暂无代码更改', color: muted))
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          for (final l in cx.diff.split('\n'))
                            SelectableText(
                              l,
                              style: TextStyle(
                                fontSize: 12,
                                fontFamily: 'monospace',
                                color: l.startsWith('+')
                                    ? accent
                                    : l.startsWith('-')
                                    ? Colors.red
                                    : muted,
                              ),
                            ),
                        ],
                      ),
              if (panel == 'phone')
                ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    label('Android 设备控制', size: 18, weight: FontWeight.w600),
                    const SizedBox(height: 10),
                    Text(device, style: TextStyle(color: muted)),
                    const SizedBox(height: 18),
                    const Text(
                      '先在系统设置中开启无障碍服务，再选择允许操作的一个应用。授权最多持续 10 分钟，可通过屏幕上的停止按钮随时接管。',
                      style: TextStyle(height: 1.6),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: () => deviceAction('settings'),
                          child: const Text('无障碍设置'),
                        ),
                        FilledButton(
                          onPressed: () => deviceAction('start'),
                          child: const Text('选择应用并授权'),
                        ),
                        OutlinedButton(
                          onPressed: () => deviceAction('stop'),
                          child: const Text('停止控制'),
                        ),
                        TextButton(
                          onPressed: () => deviceAction('status'),
                          child: const Text('刷新状态'),
                        ),
                      ],
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    final visible = panel.isNotEmpty;
    final split = wide && !fullscreen && visible;
    final aside = wide && side && !fullscreen && (!split || w >= 1160);
    final maxW = (w - (aside ? 224 : 0) - 414).clamp(325.0, 1300.0);
    final dockW = width.clamp(325.0, maxW);
    final showChat = !visible || split;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyN, control: true):
              newChat,
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): search,
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            control: true,
            shift: true,
          ): () {
            if (cx.ready) bench.currentState?.search();
          },
          const SingleActivator(
            LogicalKeyboardKey.keyE,
            control: true,
            shift: true,
          ): () =>
              setPanel('files'),
          const SingleActivator(
            LogicalKeyboardKey.keyG,
            control: true,
            shift: true,
          ): () =>
              setPanel('git'),
          const SingleActivator(
            LogicalKeyboardKey.keyT,
            control: true,
            shift: true,
          ): () async {
            setPanel('terminal');
            if (cx.ready) {
              try {
                await shellTabs.create(cx.cwd);
              } catch (e) {
                toast(error(e));
              }
            }
          },
          const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
              setState(() => side = !side),
          const SingleActivator(
            LogicalKeyboardKey.backquote,
            control: true,
          ): () =>
              setPanel(panel == 'terminal' ? '' : 'terminal'),
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (visible)
              setPanel('');
            else
              focus.unfocus();
          },
        },
        child: PopScope(
          canPop: !visible && (!side || wide),
          onPopInvokedWithResult: (did, _) {
            if (!did) {
              if (visible)
                setPanel('');
              else
                setState(() => side = false);
            }
          },
          child: Scaffold(
            body: SafeArea(
              child: Stack(
                children: [
                  Row(
                    children: [
                      if (aside) ...[rail(), sep()],
                      if (showChat)
                        Expanded(
                          child: Column(
                            children: [
                              top(),
                              line(),
                              Expanded(child: chat()),
                            ],
                          ),
                        ),
                      if (split)
                        MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onHorizontalDragUpdate: (d) => setState(
                              () => width = (dockW - d.delta.dx).clamp(
                                325.0,
                                maxW,
                              ),
                            ),
                            child: SizedBox(
                              width: 7,
                              child: Center(child: sep()),
                            ),
                          ),
                        ),
                      SizedBox(
                        key: const ValueKey('dock'),
                        width: visible ? (split ? dockW : w) : 0,
                        child: Offstage(offstage: !visible, child: companion()),
                      ),
                    ],
                  ),
                  if (side && !wide) ...[
                    Positioned.fill(
                      child: GestureDetector(
                        onTap: () => setState(() => side = false),
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: .25),
                        ),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Material(elevation: 8, child: rail()),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class KeyDialog extends StatefulWidget {
  const KeyDialog({super.key});
  @override
  State<KeyDialog> createState() => _KeyDialogState();
}

class _KeyDialogState extends State<KeyDialog> {
  final keyInput = TextEditingController();
  @override
  void dispose() {
    keyInput.clear();
    keyInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('OpenAI API 密钥'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('密钥将交给这台平板上的 Codex CLI 保存。手动终端拥有该目录的访问权限。API 调用可能产生费用。'),
            const SizedBox(height: 16),
            TextField(
              controller: keyInput,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              keyboardType: TextInputType.visiblePassword,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(
                labelText: 'API Key',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      ValueListenableBuilder(
        valueListenable: keyInput,
        builder: (_, value, child) => FilledButton(
          onPressed: value.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, value.text.trim()),
          child: const Text('交给 Codex 登录'),
        ),
      ),
    ],
  );
}
