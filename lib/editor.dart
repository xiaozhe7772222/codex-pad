import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/styles/github.dart';
import 'package:re_highlight/styles/github-dark.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/diff.dart';

final _langs = {
  'bash': langBash,
  'python': langPython,
  'typescript': langTypescript,
  'javascript': langJavascript,
  'java': langJava,
  'kotlin': langKotlin,
  'go': langGo,
  'dart': langDart,
  'cpp': langCpp,
  'c': langC,
  'rust': langRust,
  'css': langCss,
  'xml': langXml,
  'json': langJson,
  'sql': langSql,
  'markdown': langMarkdown,
  'yaml': langYaml,
  'ini': langIni,
  'lua': langLua,
  'ruby': langRuby,
  'php': langPhp,
  'swift': langSwift,
  'diff': langDiff,
};
String languageFor(String path) {
  final ext = path.toLowerCase().split('.').last;
  return switch (ext) {
    'mjs' || 'cjs' || 'jsx' || 'js' => 'javascript',
    'ts' || 'tsx' || 'mts' => 'typescript',
    'py' || 'pyw' => 'python',
    'sh' || 'zsh' => 'bash',
    'h' || 'hpp' || 'cc' || 'cxx' => 'cpp',
    'kt' || 'kts' => 'kotlin',
    'rs' => 'rust',
    'rb' => 'ruby',
    'md' || 'mdx' => 'markdown',
    'html' || 'htm' || 'svg' => 'xml',
    'yml' => 'yaml',
    'toml' => 'ini',
    'jsonc' => 'json',
    'patch' => 'diff',
    _ => _langs.containsKey(ext) ? ext : 'text',
  };
}

String? runCommandFor(String path) {
  if (path.isEmpty ||
      path.startsWith('/') ||
      path.split('/').any((s) => s.isEmpty || s == '.' || s == '..') ||
      RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(path))
    return null;
  final target = "'./${path.replaceAll("'", "'\\''")}'";
  return switch (path.toLowerCase().split('.').last) {
    'py' => 'python3 -- $target',
    'js' || 'mjs' || 'cjs' || 'ts' || 'mts' => 'node -- $target',
    'sh' || 'bash' => 'bash -- $target',
    _ => null,
  };
}

/// Only compare a full document when the user needs an exact dirty check.
/// Selection changes and the blink timer must not serialize megabytes of text.
class CodeBuffer {
  CodeBuffer(this.dir, this.name, this.sig, this.base, this.bom, this.crlf)
    : editor = CodeLineEditingController.fromText(
        base,
        CodeLineOptions(indentSize: languageFor(name) == 'python' ? 4 : 2),
      ) {
    lastLines = editor.codeLines;
    find = CodeFindController(editor);
    editor.addListener(_observe);
  }
  final List<String> dir;
  final String name;
  String sig, base;
  final bool bom, crlf;
  final CodeLineEditingController editor;
  late final CodeFindController find;
  final focus = FocusNode();
  final dirty = ValueNotifier(false);
  late CodeLines lastLines;
  Timer? _check;
  bool wrap = false;
  bool disposed = false;
  String get path => [...dir, name].join('/');
  bool get changed => editor.text != base;
  void _observe() {
    if (identical(lastLines, editor.codeLines)) return;
    lastLines = editor.codeLines;
    if (!dirty.value) dirty.value = true;
    _check?.cancel();
    _check = Timer(const Duration(milliseconds: 400), () {
      if (!disposed) dirty.value = changed;
    });
  }

  void saved(String data, String revision) {
    sig = revision;
    base = data;
    dirty.value = changed;
  }

  void go(int line, [int col = 0]) {
    if (disposed) return;
    final li = (line - 1).clamp(0, editor.lineCount - 1);
    var loc = editor.lineIndex2Index(li);
    while (loc.chunkIndex >= 0) {
      editor.expandChunk(loc.index);
      final next = editor.lineIndex2Index(li);
      if (next == loc) break;
      loc = next;
    }
    if (loc.index < 0) return;
    editor.selection = CodeLineSelection.collapsed(
      index: loc.index,
      offset: col.clamp(0, editor.codeLines[loc.index].length),
    );
    editor.makeCursorCenterIfInvisible();
  }

  void dispose() {
    disposed = true;
    _check?.cancel();
    editor.removeListener(_observe);
    find.dispose();
    editor.dispose();
    focus.dispose();
    dirty.dispose();
  }
}

class _SelectionMenu implements SelectionToolbarController {
  const _SelectionMenu();
  @override
  void hide(BuildContext context) {}
  @override
  void show({
    required BuildContext context,
    required CodeLineEditingController controller,
    required TextSelectionToolbarAnchors anchors,
    Rect? renderRect,
    required LayerLink layerLink,
    required ValueNotifier<bool> visibility,
  }) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final point = overlay.globalToLocal(anchors.primaryAnchor);
    final entries = <String, VoidCallback>{
      if (!controller.selection.isCollapsed) '复制': controller.copy,
      if (!controller.selection.isCollapsed) '剪切': controller.cut,
      '粘贴': controller.paste,
      '全选': controller.selectAll,
    };
    showMenu<void>(
      context: context,
      position: RelativeRect.fromSize(point & const Size(1, 1), overlay.size),
      items: [
        for (final e in entries.entries)
          PopupMenuItem<void>(onTap: e.value, height: 38, child: Text(e.key)),
      ],
    );
  }
}

class _FindBar extends StatelessWidget implements PreferredSizeWidget {
  const _FindBar(this.c);
  final CodeFindController c;
  @override
  Size get preferredSize => Size.fromHeight(
    c.value == null
        ? 0
        : c.value!.replaceMode
        ? 118
        : 80,
  );
  @override
  Widget build(BuildContext context) {
    final v = c.value;
    if (v == null) return const SizedBox.shrink();
    final result = v.result, cs = Theme.of(context).colorScheme;
    final count = result?.matches.length ?? 0;
    Widget button(
      IconData icon,
      String tip,
      VoidCallback? action, [
      bool active = false,
    ]) => IconButton(
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: active ? cs.primaryContainer : null,
      ),
      icon: Icon(icon, size: 17),
      tooltip: tip,
      onPressed: action,
    );
    Widget field(bool replace) => Expanded(
      child: TextField(
        controller: replace ? c.replaceInputController : c.findInputController,
        focusNode: replace ? c.replaceInputFocusNode : c.findInputFocusNode,
        style: const TextStyle(fontSize: 13),
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          hintText: replace ? '替换为' : '查找',
          isDense: true,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 7,
          ),
        ),
        onSubmitted: (_) => replace ? c.replaceMatch() : c.nextMatch(),
        onEditingComplete: () {},
      ),
    );
    return Material(
      elevation: 1,
      color: cs.surfaceContainerLow,
      child: SizedBox(
        height: preferredSize.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              Row(
                children: [
                  field(false),
                  button(
                    Icons.keyboard_arrow_up,
                    '上一个',
                    count == 0 ? null : c.previousMatch,
                  ),
                  button(
                    Icons.keyboard_arrow_down,
                    '下一个',
                    count == 0 ? null : c.nextMatch,
                  ),
                  button(Icons.close, '结束查找', c.close),
                ],
              ),
              if (v.replaceMode)
                Row(
                  children: [
                    field(true),
                    button(
                      Icons.find_replace,
                      '替换当前',
                      count == 0 ? null : c.replaceMatch,
                    ),
                    button(
                      Icons.done_all,
                      '全部替换',
                      count == 0 ? null : c.replaceAllMatches,
                    ),
                  ],
                ),
              Row(
                children: [
                  button(
                    Icons.find_replace,
                    '显示替换',
                    c.toggleMode,
                    v.replaceMode,
                  ),
                  button(
                    Icons.text_fields,
                    '区分大小写',
                    c.toggleCaseSensitive,
                    v.option.caseSensitive,
                  ),
                  button(Icons.code, '正则表达式', c.toggleRegex, v.option.regex),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      v.searching
                          ? '查找中…'
                          : count == 0
                          ? '0 个匹配'
                          : '${result!.index + 1} / $count',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SourceEditor extends StatelessWidget {
  const SourceEditor({
    super.key,
    required this.buffer,
    required this.saving,
    required this.onSave,
    required this.onGo,
    required this.onSearch,
  });
  final CodeBuffer buffer;
  final bool saving;
  final VoidCallback onSave, onGo, onSearch;
  @override
  Widget build(BuildContext context) {
    final f = buffer,
        cs = Theme.of(context).colorScheme,
        dark = Theme.of(context).brightness == Brightness.dark;
    final language = languageFor(f.name), lang = _langs[language];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): onSave,
        const SingleActivator(LogicalKeyboardKey.keyG, control: true): onGo,
        const SingleActivator(
          LogicalKeyboardKey.keyF,
          control: true,
          shift: true,
        ): onSearch,
        const SingleActivator(LogicalKeyboardKey.keyH, control: true):
            f.find.replaceMode,
        if (f.find.value != null)
          const SingleActivator(LogicalKeyboardKey.escape): f.find.close,
      },
      child: Column(
        children: [
          Expanded(
            child: CodeEditor(
              key: ObjectKey(f),
              controller: f.editor,
              focusNode: f.focus,
              readOnly: saving,
              wordWrap: f.wrap,
              autofocus: false,
              findController: f.find,
              findBuilder: (context, c, _) => _FindBar(c),
              padding: const EdgeInsets.fromLTRB(6, 10, 10, 30),
              toolbarController: const _SelectionMenu(),
              leadingDivider: Container(
                width: 1,
                color: cs.outlineVariant.withValues(alpha: .55),
              ),
              style: CodeEditorStyle(
                fontFamily: 'monospace',
                fontSize: 13.5,
                fontHeight: 1.5,
                textColor: cs.onSurface,
                backgroundColor: cs.surface,
                cursorColor: cs.primary,
                cursorLineColor: cs.primary.withValues(alpha: .05),
                selectionColor: cs.primary.withValues(alpha: .22),
                codeTheme: lang == null || f.base.length > 450000
                    ? null
                    : CodeHighlightTheme(
                        languages: {
                          language: CodeHighlightThemeMode(
                            mode: lang,
                            maxSize: 480000,
                            maxLineLength: 4000,
                          ),
                        },
                        theme: dark ? githubDarkTheme : githubTheme,
                      ),
              ),
              indicatorBuilder: (context, e, c, n) => Row(
                children: [
                  DefaultCodeLineNumber(
                    controller: e,
                    notifier: n,
                    minNumberCount: 3,
                    textStyle: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurfaceVariant.withValues(alpha: .65),
                    ),
                    focusedTextStyle: TextStyle(
                      fontSize: 11.5,
                      color: cs.primary,
                    ),
                  ),
                  DefaultCodeChunkIndicator(
                    width: 16,
                    controller: c,
                    notifier: n,
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            height: 30,
            child: Row(
              children: [
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '$language   ·   UTF-8${f.bom ? " BOM" : ""}   ·   ${f.crlf ? "CRLF" : "LF"}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
                ),
                InkWell(
                  onTap: onGo,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: ValueListenableBuilder<CodeLineEditingValue>(
                      valueListenable: f.editor,
                      builder: (_, v, __) => Text(
                        '行 ${f.editor.index2lineIndex(v.selection.extentIndex) + 1}   列 ${v.selection.extentOffset + 1}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
