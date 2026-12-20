import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class WorkspaceService {
  const WorkspaceService(this.cwd);
  final String cwd;
  static const _runtime = MethodChannel('pad/runtime');
  Future<Map<String, dynamic>> call(Map<String, dynamic> q) async {
    final raw = await _runtime.invokeMethod<String>('workspace', {
      'cwd': cwd,
      'json': jsonEncode(q),
    });
    if (raw == null) throw const FormatException('文件服务没有返回数据');
    final v = jsonDecode(raw) as Map<String, dynamic>;
    if (v.containsKey('error')) throw WorkspaceException(v['error'].toString());
    return v;
  }
}

class WorkspaceException implements Exception {
  const WorkspaceException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SearchState {
  String term = '', glob = '';
  bool regex = false, matchCase = false, hidden = false, more = false;
  List results = [];
  void invalidate() {
    results = [];
    more = false;
  }
}

class ProjectSearch extends StatefulWidget {
  const ProjectSearch({super.key, required this.service, required this.state});
  final WorkspaceService service;
  final SearchState state;
  @override
  State<ProjectSearch> createState() => _ProjectSearchState();
}

class _ProjectSearchState extends State<ProjectSearch> {
  SearchState get s => widget.state;
  late final keyword = TextEditingController(text: s.term);
  late final glob = TextEditingController(text: s.glob);
  bool busy = false;
  String error = '';
  @override
  void dispose() {
    keyword.dispose();
    glob.dispose();
    super.dispose();
  }

  void invalidate() {
    setState(() {
      error = '';
      s.invalidate();
    });
  }

  Future<void> submit() async {
    if (busy || s.term.isEmpty) return;
    setState(() {
      busy = true;
      error = '';
      s.invalidate();
    });
    try {
      final result = await widget.service({
        'op': 'search',
        'term': s.term,
        'glob': s.glob.trim(),
        'case': s.matchCase,
        'regex': s.regex,
        'hidden': s.hidden,
      });
      if (!mounted) return;
      s.results = result['matches'] as List;
      s.more = result['more'] == true;
      if (s.results.isEmpty) error = '未找到匹配的行';
    } catch (e) {
      if (mounted) error = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget input(
      TextEditingController c,
      String hint,
      ValueChanged<String> change, {
      bool primary = false,
    }) => TextField(
      controller: c,
      autofocus: primary,
      enabled: !busy,
      autocorrect: false,
      enableSuggestions: false,
      maxLength: 500,
      textInputAction: TextInputAction.search,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
        isDense: true,
        counterText: '',
        border: const OutlineInputBorder(),
        hintText: hint,
        suffixIcon: primary
            ? IconButton(
                onPressed: busy ? null : submit,
                tooltip: '搜索',
                icon: const Icon(Icons.search, size: 19),
              )
            : null,
      ),
      onSubmitted: (_) => submit(),
      onChanged: (v) {
        change(v);
        invalidate();
      },
    );
    Widget mode(String label, bool enabled, ValueChanged<bool> set) =>
        FilterChip(
          label: Text(label, style: const TextStyle(fontSize: 12)),
          visualDensity: VisualDensity.compact,
          selected: enabled,
          onSelected: busy
              ? null
              : (v) {
                  set(v);
                  invalidate();
                },
        );
    return Dialog(
      insetPadding: const EdgeInsets.all(14),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 690,
        height: 608,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '项目搜索   ${widget.service.cwd}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
            Expanded(
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          input(
                            keyword,
                            '搜索已保存的文件',
                            (v) => s.term = v,
                            primary: true,
                          ),
                          const SizedBox(height: 8),
                          input(
                            glob,
                            '限定文件，如 *.py 或 src/**',
                            (v) => s.glob = v,
                          ),
                          Wrap(
                            spacing: 6,
                            children: [
                              mode('大小写', s.matchCase, (v) => s.matchCase = v),
                              mode('正则', s.regex, (v) => s.regex = v),
                              mode('隐藏文件', s.hidden, (v) => s.hidden = v),
                            ],
                          ),
                          if (busy) const LinearProgressIndicator(minHeight: 2),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            child: Text(
                              error.isNotEmpty
                                  ? error
                                  : s.results.isEmpty
                                  ? '按回车搜索，遵循 .gitignore，单个文件上限 2 MiB'
                                  : '${s.results.length} 行匹配${s.more ? " · 结果已截断，可缩小搜索范围" : ""}',
                              style: TextStyle(
                                fontSize: 12,
                                color: error.isNotEmpty
                                    ? cs.error
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SliverList.builder(
                    itemCount: s.results.length,
                    itemBuilder: (context, i) {
                      final row = s.results[i];
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.description_outlined,
                          size: 19,
                          color: cs.primary,
                        ),
                        minLeadingWidth: 16,
                        horizontalTitleGap: 8,
                        title: Text(
                          '${row[0]}  ·  ${row[1]} 行',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          row[2],
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                        onTap: () => Navigator.pop(context, row),
                      );
                    },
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
