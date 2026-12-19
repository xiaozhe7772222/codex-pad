import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Small, passive Markdown renderer. Model output never becomes a web view,
/// image, URL handler or executable action. A fence can still be streaming.
class AgentReply extends StatelessWidget {
  const AgentReply({super.key, required this.text});

  final String text;

  static final _open = RegExp(r'^[ \t]*(`{3,}|~{3,})[ \t]*(.*)$');
  static final _close = RegExp(r'^[ \t]*(`{3,}|~{3,})[ \t]*$');
  static final _heading = RegExp(r'^(#{1,6})[ \t]+(.+)$');
  static final _list = RegExp(
    r'^([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+(?:\[([ xX])\][ \t]+)?(.+)$',
  );
  static final _inline = RegExp(
    r'`([^`\n]+)`|\*\*([^*\n]+)\*\*|__([^_\n]+)__|~~([^~\n]+)~~',
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final blocks = <Widget>[];
    const body = TextStyle(fontSize: 15, height: 1.6);
    final plain = body.copyWith(color: colors.onSurface);
    final literal = TextStyle(
      color: colors.onSurface,
      fontFamily: 'monospace',
      fontSize: 14,
      backgroundColor: colors.onSurface.withValues(alpha: .08),
    );

    Widget prose(String value, {TextStyle? style}) {
      final spans = <InlineSpan>[];
      int start = 0;
      for (final match in _inline.allMatches(value)) {
        if (match.start > start) {
          spans.add(TextSpan(text: value.substring(start, match.start)));
        }
        spans.add(
          TextSpan(
            text: match[1] ?? match[2] ?? match[3] ?? match[4],
            style: match[1] != null
                ? literal
                : match[4] != null
                ? const TextStyle(decoration: TextDecoration.lineThrough)
                : const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
        start = match.end;
      }
      spans.add(TextSpan(text: value.substring(start)));
      return Text.rich(TextSpan(children: spans), style: style ?? plain);
    }

    void append(Widget child, [double gap = 11]) {
      if (blocks.isNotEmpty) blocks.add(SizedBox(height: gap));
      blocks.add(child);
    }

    final paragraph = <String>[];
    void flush() {
      if (paragraph.isEmpty) return;
      append(prose(paragraph.join('\n')));
      paragraph.clear();
    }

    bool listContinues = false;
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      final fence = _open.firstMatch(line);
      final heading = _heading.firstMatch(trimmed);
      final item = _list.firstMatch(line);
      final quote = trimmed.startsWith('>');
      final rule = trimmed == '---' || trimmed == '***' || trimmed == '___';
      if (trimmed.isNotEmpty &&
          fence == null &&
          heading == null &&
          item == null &&
          !quote &&
          !rule) {
        paragraph.add(line);
        listContinues = false;
        continue;
      }

      flush();
      final gap = listContinues ? 4.0 : 9.0;
      listContinues = item != null;
      if (fence != null) {
        final delimiter = fence[1]!;
        final lang = fence[2]!.trim().split(RegExp(r'\s+')).first;
        final start = ++i;
        for (; i < lines.length; i++) {
          final close = _close.firstMatch(lines[i])?[1];
          if (close != null && close.startsWith(delimiter)) break;
        }
        append(
          _CodeBlock(
            language: lang,
            source: lines.sublist(start, i).join('\n'),
          ),
        );
      } else if (heading != null) {
        final level = heading[1]!.length;
        append(
          prose(
            heading[2]!,
            style: plain.copyWith(
              fontSize: level == 1
                  ? 21
                  : level == 2
                  ? 18
                  : 16,
              height: 1.4,
              fontWeight: FontWeight.w700,
            ),
          ),
          16,
        );
      } else if (item != null) {
        final indent = item[1]!.replaceAll('\t', '  ').length.clamp(0, 8);
        final prefix = item[2]!;
        final marker = switch (item[3]) {
          'x' || 'X' => '☑',
          ' ' => '☐',
          _ => prefix.length == 1 ? '•' : prefix,
        };
        append(
          Padding(
            padding: EdgeInsets.only(left: indent * 6.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 3, right: 9),
                  child: Text(
                    marker,
                    style: plain.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Expanded(child: prose(item[4]!)),
              ],
            ),
          ),
          gap,
        );
      } else if (quote) {
        final quoted = [trimmed.substring(1).trimLeft()];
        while (i + 1 < lines.length &&
            lines[i + 1].trimLeft().startsWith('>')) {
          quoted.add(lines[++i].trimLeft().substring(1).trimLeft());
        }
        append(
          Container(
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: colors.outlineVariant, width: 3),
              ),
            ),
            padding: const EdgeInsets.only(left: 12),
            child: prose(
              quoted.join('\n'),
              style: plain.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
        );
      } else if (rule) {
        append(const Divider(height: 1));
      }
    }
    flush();
    return SelectionArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      ),
    );
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.language, required this.source});
  final String language;
  final String source;

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: source));
      message = '代码已复制';
    } on PlatformException {
      message = '复制失败，请长按选择代码';
    }
    if (!context.mounted || messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(milliseconds: 1300),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final codeStyle = TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      height: 1.55,
      color: colors.onSurface,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: dark ? const Color(0xff171819) : const Color(0xfff7f7f8),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: colors.onSurface.withValues(alpha: .09)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(15, 3, 5, 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      language.isEmpty ? '代码' : language,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '复制代码',
                    icon: const Icon(Icons.copy_outlined, size: 16),
                    onPressed: source.isEmpty ? null : () => _copy(context),
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: colors.onSurface.withValues(alpha: .08)),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 15),
            child: Text.rich(
              _highlight(dark),
              style: codeStyle,
              softWrap: true,
            ),
          ),
        ],
      ),
    );
  }

  // A line-oriented lexical pass, not a language parser. Tokens only change
  // presentation. Both the clipboard and selectable text keep the original body.
  static final _tokens = RegExp(
    r'''("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)'''
    r'|(//[^\n]*|#[^\n]*|--[ \t][^\n]*)'
    r'|(\b(?:0x[0-9a-fA-F]+|\d+(?:\.\d+)?)\b)'
    r'|(\b[a-zA-Z_]\w*\b)',
  );
  static const _keywords = {
    'abstract',
    'as',
    'async',
    'await',
    'break',
    'case',
    'catch',
    'class',
    'const',
    'continue',
    'def',
    'default',
    'do',
    'else',
    'enum',
    'except',
    'extends',
    'export',
    'false',
    'False',
    'final',
    'finally',
    'fn',
    'for',
    'from',
    'fun',
    'function',
    'if',
    'implements',
    'import',
    'in',
    'interface',
    'is',
    'let',
    'match',
    'new',
    'None',
    'null',
    'package',
    'print',
    'private',
    'public',
    'raise',
    'return',
    'static',
    'struct',
    'switch',
    'throw',
    'true',
    'True',
    'try',
    'val',
    'var',
    'void',
    'while',
    'with',
    'yield',
  };
  static const _sql = {
    'select',
    'from',
    'where',
    'join',
    'order',
    'by',
    'as',
    'and',
    'or',
    'group',
    'insert',
    'into',
    'values',
    'update',
    'set',
    'limit',
    'on',
    'create',
    'table',
    'delete',
    'distinct',
    'not',
    'null',
  };
  static const _shell = {
    'cd',
    'export',
    'echo',
    'if',
    'else',
    'then',
    'fi',
    'do',
    'done',
    'for',
    'in',
    'while',
    'case',
    'esac',
    'exit',
    'set',
    'test',
    'source',
  };

  TextSpan _highlight(bool dark) {
    final lang = language.toLowerCase();
    if (source.length > 32768 || lang == 'text' || lang == 'plain') {
      return TextSpan(text: source);
    }
    final string = dark ? const Color(0xff96dbb3) : const Color(0xff08613e);
    final comment = dark ? const Color(0xffa4abb5) : const Color(0xff626971);
    final number = dark ? const Color(0xffffbf8e) : const Color(0xff934714);
    final keyword = dark ? const Color(0xffc3aeff) : const Color(0xff653ab3);
    final spans = <InlineSpan>[];
    if (lang == 'diff' || lang == 'patch') {
      for (final line in source.split('\n')) {
        final color = line.startsWith('+')
            ? string
            : line.startsWith('-')
            ? (dark ? const Color(0xffffa8a8) : const Color(0xffad2e2e))
            : line.startsWith('@@')
            ? keyword
            : null;
        spans.add(
          TextSpan(
            text: spans.isEmpty ? line : '\n$line',
            style: TextStyle(color: color),
          ),
        );
      }
      return TextSpan(children: spans);
    }
    int start = 0;
    for (final match in _tokens.allMatches(source)) {
      final word = match[4];
      if (word != null) {
        final recognized = switch (lang) {
          'sql' => _sql.contains(word.toLowerCase()),
          'sh' || 'bash' || 'zsh' || 'shell' => _shell.contains(word),
          'json' => word == 'true' || word == 'false' || word == 'null',
          _ => _keywords.contains(word),
        };
        if (!recognized) continue;
      }
      if (match.start > start) {
        spans.add(TextSpan(text: source.substring(start, match.start)));
      }
      final color = match[1] != null
          ? string
          : match[2] != null
          ? comment
          : match[3] != null
          ? number
          : keyword;
      spans.add(
        TextSpan(
          text: match[0],
          style: TextStyle(color: color),
        ),
      );
      start = match.end;
    }
    spans.add(TextSpan(text: source.substring(start)));
    return TextSpan(children: spans);
  }
}
