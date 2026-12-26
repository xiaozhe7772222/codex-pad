import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

const _channel = MethodChannel('pad/browser');
const _viewType = 'pad/browser/view';
_BrowserPaneState? _owner;

/// The Kotlin host also checks the native window, the grant and the snapshot.
Future<String> browserTool(String action, Map<String, dynamic> args) async {
  final pane = _owner;
  if (pane == null || !pane._canUse) {
    throw StateError('打开浏览器面板并由用户点击「允许 Agent」。');
  }
  final value = await _channel.invokeMethod<String>('tool', {
    ...args,
    'action': action,
  });
  if (value == null || value.isEmpty) {
    throw StateError('没有收到网页操作结果，请重新观察。');
  }
  final decoded = jsonDecode(value);
  if (decoded is Map && (decoded['error'] ?? '').toString().isNotEmpty) {
    throw StateError('网页返回 ${decoded['error']}，请重新观察页面。');
  }
  return value;
}

/// Trusted preview route. The native host checks the live process URL and
/// confines the tab to its random local prefix. This grants no browser tools.
Future<Map<String, dynamic>> openProjectPreview(
  String url,
  bool Function() active,
) async {
  if (!RegExp(r'^http://127\.0\.0\.1:[0-9]{1,5}/[a-f0-9]{32}/index\.html$')
      .hasMatch(url)) {
    throw StateError('预览地址无效');
  }
  bool shown() =>
      active() &&
      _owner?._foreground == true &&
      _owner?._shown == true &&
      _owner?._viewReady == true;
  for (var n = 0; n < 65 && active() && !shown(); n++) {
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
  if (!shown()) throw StateError('请在前台打开浏览器后重试');
  await pauseBrowser();
  if (!shown()) throw StateError('预览已取消');
  final started = await _channel.invokeMapMethod('preview', {'url': url});
  final id = started?['id'];
  if (id == null || started?['preview'] != true) throw StateError('未能创建预览标签页');
  for (var n = 0; n < 90 && shown(); n++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (!shown()) break;
    final state = await _channel.invokeMapMethod('state');
    if (state?['id'] != id || state?['url'] != url)
      throw StateError('预览标签已切换。');
    if ((state?['error'] ?? '').toString().isNotEmpty)
      throw StateError('本地预览加载失败，请检查 public/index.html');
    if (state != null &&
        state['progress'] == 100 &&
        state['finished'] == true) {
      return state.map((key, value) => MapEntry(key.toString(), value));
    }
  }
  throw StateError('未能确认页面加载完成。');
}

/// Runs a page-owned acceptance hook in the current preview tab. The hook is
/// optional; when present it must be a function returning a JSON-like result
/// (or a Promise for one). This does not grant general browser tools.
Future<Map<String, dynamic>> checkProjectPreview() async {
  final value = await _channel.invokeMethod<String>('previewCheck');
  if (value == null || value.isEmpty) throw StateError('没有收到预览验收结果。');
  final decoded = jsonDecode(value);
  if (decoded is! Map) throw StateError('预览验收结果无效。');
  return decoded.map((key, value) => MapEntry(key.toString(), value));
}

String formatPreviewCheck(Map<String, dynamic> result) {
  final scriptError = (result['scriptError'] ?? '').toString().trim();
  final suffix = scriptError.isEmpty ? '' : '；检测到脚本错误：$scriptError';
  if (result['supported'] != true) {
    return '页面已加载，但未提供 window.__codexPadPreviewTest 验收脚本，只能确认加载完成$suffix。';
  }
  final error = (result['error'] ?? '').toString().trim();
  if (error.isNotEmpty) {
    return '页面已加载，但预览验收执行失败：$error$suffix。';
  }
  final value = result['result'];
  if (value is! Map) {
    return '页面已加载，预览验收返回无效结果$suffix。';
  }
  final passed = value['passed'] == true;
  final cases = value['cases'];
  var total = 0, ok = 0;
  final failed = <String>[];
  if (cases is List) {
    for (final item in cases) {
      if (item is! Map) continue;
      total++;
      if (item['ok'] == true) {
        ok++;
        continue;
      }
      final name = (item['name'] ?? '').toString().trim();
      final detail = (item['detail'] ?? '').toString().trim();
      failed.add(
        name.isEmpty
            ? (detail.isEmpty ? '未命名用例' : detail)
            : (detail.isEmpty ? name : '$name（$detail）'),
      );
    }
  }
  final summary = total == 0 ? '' : '（$ok/$total）';
  if (passed) return '页面已加载，交互验收通过$summary$suffix。';
  final reason = failed.isEmpty ? '' : '；失败：${failed.take(4).join('；')}';
  return '页面已加载，交互验收未通过$summary$reason$suffix。';
}

Future<void> dismissProjectPreview(String url) async {
  await _channel.invokeMethod('dismissPreview', {'url': url});
}

Future<void> pauseBrowser() async {
  _owner?._granted = false;
  try {
    await _channel.invokeMethod<void>('pause');
  } on MissingPluginException {
    // The native host has already detached.
  } on PlatformException {
    // Never re-enable Dart calls based on a failed revoke.
  }
}

String _resolve(String input) {
  final v = input.trim();
  if (v.isEmpty) return '';
  if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://').hasMatch(v)) {
    final u = Uri.tryParse(v);
    if (u == null ||
        (u.scheme != 'https' && u.scheme != 'http') ||
        u.host.isEmpty ||
        u.userInfo.isNotEmpty) {
      throw const FormatException('请使用 HTTPS、本机或局域网网址');
    }
    return u.toString();
  }
  if (RegExp(
    r'^(?:data|javascript|file|intent|content|about|blob|mailto|tel):',
    caseSensitive: false,
  ).hasMatch(v)) {
    throw const FormatException('不支持这种链接');
  }
  final local = RegExp(
    r'^(?:localhost|\[::1\]|(?:127|10)\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(?:1[6-9]|2\d|3[01])\.\d+\.\d+)(?=[:/?#]|$)',
    caseSensitive: false,
  ).hasMatch(v);
  if (!RegExp(r'\s').hasMatch(v) &&
      (local || v.split('/').first.contains('.'))) {
    final target = Uri.tryParse('${local ? 'http' : 'https'}://$v');
    if (target == null || target.userInfo.isNotEmpty || target.host.isEmpty) {
      throw const FormatException('请检查网址');
    }
    return target.toString();
  }
  return Uri.https('www.bing.com', '/search', {'q': v}).toString();
}

class BrowserPane extends StatefulWidget {
  const BrowserPane({super.key, required this.onQuote});
  final ValueChanged<String> onQuote;

  @override
  State<BrowserPane> createState() => _BrowserPaneState();
}

class _BrowserPaneState extends State<BrowserPane> with WidgetsBindingObserver {
  final _address = TextEditingController();
  final _focus = FocusNode();
  final _tabsScroll = ScrollController();
  final _activeKey = GlobalKey();
  Map<dynamic, dynamic> _state = {};
  bool _foreground = true, _shown = true, _granted = false;
  bool _viewReady = false;
  String? _problem;

  String get _url => _state['url']?.toString() ?? '';
  bool get _allowed => _state['allowed'] == true;
  bool get _canUse =>
      mounted &&
      _shown &&
      _viewReady &&
      _foreground &&
      _allowed &&
      _granted &&
      ModalRoute.of(context)?.isCurrent != false;
  bool get _pending => _state['pending'] == true;
  int get _progress => _state['progress'] as int? ?? 100;
  int? get _id => _state['id'] as int?;
  List<Map> get _tabs =>
      (_state['tabs'] as List? ?? []).whereType<Map>().toList();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _owner = this;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed' && mounted && _owner == this) {
        _apply(call.arguments);
      }
    });
    _focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    if (_focus.hasFocus) {
      if (_allowed) unawaited(pauseBrowser());
      _address.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _address.text.length,
      );
    } else if (_address.text != _url) {
      _address.text = _url;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (!visible && _shown && _owner == this) unawaited(pauseBrowser());
    _shown = visible;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground && _owner == this) unawaited(pauseBrowser());
  }

  @override
  void dispose() {
    if (_owner == this) {
      unawaited(pauseBrowser());
      _owner = null;
      _channel.setMethodCallHandler(null);
    }
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    _address.dispose();
    _tabsScroll.dispose();
    super.dispose();
  }

  void _apply(dynamic result) {
    if (result is! Map || !mounted || _owner != this) return;
    final changed = _id != result['id'];
    setState(() {
      _state = result;
      if (!_allowed) _granted = false;
      if (!_focus.hasFocus || changed) {
        if (_address.text != _url) _address.text = _url;
      }
    });
    if (changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _activeKey.currentContext;
        if (mounted && target != null && _tabsScroll.hasClients) {
          _tabsScroll.position.ensureVisible(
            target.findRenderObject()!,
            alignment: .5,
          );
        }
      });
    }
  }

  void _error(Object e) {
    if (!mounted) return;
    final message = switch (e) {
      PlatformException p => p.message ?? '浏览器操作失败',
      FormatException f => f.message,
      _ => '浏览器暂时不可用，请重新打开面板',
    };
    setState(() => _problem = message);
  }

  Future<void> _act(String method, [Map<String, dynamic>? args]) async {
    if (!mounted || _owner != this) return;
    if (method != 'state') {
      _focus.unfocus();
      _granted = false;
    }
    if (_problem != null) setState(() => _problem = null);
    try {
      final result = await _channel.invokeMethod<dynamic>(method, args);
      if (!mounted || _owner != this) return;
      if (method == 'quote') {
        final data = jsonDecode(result as String) as Map;
        final text = (data['text'] ?? '').toString().trim();
        if (text.isEmpty) throw const FormatException('没有可引用的网页文字');
        final url = data['url'];
        final title = data['title'];
        widget.onQuote(
          '网页引用 · $title\n$url\n${text.split('\n').map((line) => '> $line').join('\n')}\n',
        );
      } else {
        _apply(result);
        if (method == 'allow') _granted = _allowed && _foreground && _shown;
        if (method == 'new') _focus.requestFocus();
      }
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _open(String text) async {
    try {
      final url = _resolve(text);
      if (url.isNotEmpty) await _act('open', {'url': url});
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _grant() async {
    if (_allowed) {
      await pauseBrowser();
      return;
    }
    _focus.unfocus();
    final id = _id;
    final url = _url;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('允许 Agent 操作当前标签页？'),
        content: const Text(
          'Agent 可以读取页面文字、打开网站、点击链接和填写内容。网页内容可能发送给当前模型。请勿在敏感页面授权。\n\n触摸网页、切换标签或点击「接管」即可收回控制。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('允许本次操作'),
          ),
        ],
      ),
    );
    if (ok == true &&
        mounted &&
        _owner == this &&
        id == _id &&
        url == _url &&
        _shown &&
        _foreground) {
      await _act('allow');
    }
  }

  Widget _icon(
    IconData icon,
    String hint,
    VoidCallback? action, {
    double size = 18,
  }) => IconButton(
    tooltip: hint,
    onPressed: action,
    icon: Icon(icon, size: size),
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 34, height: 34),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );

  Widget _strip(ColorScheme c) => ColoredBox(
    color: c.surfaceContainerLow,
    child: Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            controller: _tabsScroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(6, 4, 0, 0),
            child: Row(children: [for (final tab in _tabs) _tab(tab, c)]),
          ),
        ),
        _icon(
          Icons.add_rounded,
          '新标签页  Ctrl+T',
          _tabs.length >= 8 ? null : () => _act('new'),
        ),
        const SizedBox(width: 4),
      ],
    ),
  );

  Widget _tab(Map tab, ColorScheme c) {
    final active = tab['id'] == _id;
    final text = tab['title']?.toString().trim() ?? '';
    final host = Uri.tryParse(tab['url']?.toString() ?? '')?.host ?? '';
    final label = text.isNotEmpty ? text : (host.isEmpty ? '新标签页' : host);
    return Material(
      key: active ? _activeKey : ValueKey(tab['id']),
      color: active ? c.surface : Colors.transparent,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _act('select', {'id': tab['id']}),
        child: SizedBox(
          width: 155,
          height: 36,
          child: Row(
            children: [
              const SizedBox(width: 10),
              Icon(Icons.language_rounded, size: 15, color: c.onSurfaceVariant),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: active ? c.onSurface : c.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
              _icon(
                Icons.close_rounded,
                '关闭标签页',
                () => _act('close', {'id': tab['id']}),
                size: 15,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbar(ColorScheme c, bool compact) => Padding(
    padding: const EdgeInsets.fromLTRB(5, 6, 9, 6),
    child: Row(
      children: [
        _icon(
          Icons.arrow_back_rounded,
          '后退',
          _state['canBack'] == true ? () => _act('back') : null,
        ),
        if (!compact || _state['canForward'] == true)
          _icon(
            Icons.arrow_forward_rounded,
            '前进',
            _state['canForward'] == true ? () => _act('forward') : null,
          ),
        _icon(
          _progress < 100 ? Icons.close_rounded : Icons.refresh_rounded,
          _progress < 100 ? '停止加载' : '刷新',
          _url.isEmpty ? null : () => _act('reload'),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Container(
            height: 36,
            decoration: BoxDecoration(
              color: c.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Row(
              children: [
                const SizedBox(width: 10),
                if (!compact) ...[
                  Icon(
                    _url.startsWith('https://')
                        ? Icons.lock_outline_rounded
                        : Icons.language_rounded,
                    color: c.onSurfaceVariant,
                    size: 14,
                  ),
                  const SizedBox(width: 7),
                ],
                Expanded(
                  child: TextField(
                    controller: _address,
                    focusNode: _focus,
                    onSubmitted: _open,
                    textInputAction: TextInputAction.go,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLines: 1,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration.collapsed(
                      hintText: compact ? '输入网址' : '输入网址或用 Bing 搜索',
                      hintStyle: TextStyle(
                        fontSize: 13,
                        color: c.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                _icon(
                  Icons.arrow_forward_rounded,
                  '打开',
                  () => _open(_address.text),
                  size: 16,
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _view() => PlatformViewLink(
    viewType: _viewType,
    surfaceFactory: (context, controller) => AndroidViewSurface(
      controller: controller as AndroidViewController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
      },
    ),
    onCreatePlatformView: (p) {
      final v = PlatformViewsService.initExpensiveAndroidView(
        id: p.id,
        viewType: _viewType,
        layoutDirection: TextDirection.ltr,
        onFocus: () => p.onFocusChanged(true),
      );
      v.addOnPlatformViewCreatedListener(p.onPlatformViewCreated);
      v.addOnPlatformViewCreatedListener((_) {
        if (mounted) {
          _viewReady = true;
          unawaited(_act('state'));
        }
      });
      unawaited(v.create());
      return v;
    },
  );

  Widget _start(ColorScheme c) => ColoredBox(
    color: c.surface,
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.language_rounded, size: 36, color: c.onSurfaceVariant),
            const SizedBox(height: 14),
            const Text(
              '打开网页或预览项目',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 7),
            Text(
              '使用地址栏，或选择一个本地开发端口',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: c.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final port in [5173, 3000, 8080])
                  ActionChip(
                    label: Text(':$port', style: const TextStyle(fontSize: 13)),
                    onPressed: () => _open('http://127.0.0.1:$port'),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final issue = _problem ?? (_state['error'] ?? '').toString();
    final compact = MediaQuery.sizeOf(context).width < 480;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
            _focus.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () =>
            _act('reload'),
        const SingleActivator(LogicalKeyboardKey.keyT, control: true): () =>
            _act('new'),
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
          if (_id != null) _act('close', {'id': _id});
        },
      },
      child: Material(
        color: c.surface,
        child: Column(
          children: [
            _strip(c),
            _toolbar(c, compact),
            if (issue.isNotEmpty)
              ColoredBox(
                color: c.errorContainer,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        issue,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.onErrorContainer,
                        ),
                      ),
                    ),
                    _icon(
                      Icons.refresh,
                      '重新加载',
                      _url.isEmpty ? null : () => _act('reload'),
                    ),
                    if (_problem != null)
                      _icon(
                        Icons.close,
                        '关闭提示',
                        () => setState(() => _problem = null),
                      ),
                  ],
                ),
              ),
            SizedBox(
              height: 2,
              child: _progress < 100
                  ? LinearProgressIndicator(value: _progress / 100)
                  : Divider(height: 1, color: c.outlineVariant),
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [_view(), if (_url.isEmpty) _start(c)],
              ),
            ),
            Divider(height: 1, color: c.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Row(
                children: [
                  Icon(
                    _allowed
                        ? Icons.smart_toy_outlined
                        : Icons.pan_tool_alt_outlined,
                    size: 16,
                    color: _allowed ? c.primary : c.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _allowed
                          ? (_pending ? '正在操作' : 'Agent 可操作')
                          : (_state['preview'] == true ? '本地预览' : '手动浏览'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.onSurfaceVariant, fontSize: 12),
                    ),
                  ),
                  _icon(
                    Icons.format_quote_rounded,
                    '引用选中文字或网页正文',
                    _url.isEmpty || _pending || _progress < 100
                        ? null
                        : () => _act('quote'),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: _allowed
                          ? c.onErrorContainer
                          : c.onSurface,
                      backgroundColor: _allowed
                          ? c.errorContainer
                          : c.surfaceContainerHigh,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: _viewReady && (_allowed || !_pending)
                        ? _grant
                        : null,
                    child: Text(_allowed ? '接管' : '允许 Agent'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
