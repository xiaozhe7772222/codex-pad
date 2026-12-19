import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('pad/runtime');

String normalizeBase(String input) {
  var url = input.trim().replaceFirst(RegExp(r'/+$'), '');
  final u = Uri.tryParse(url);
  if (u == null ||
      u.host.isEmpty ||
      u.userInfo.isNotEmpty ||
      u.hasQuery ||
      u.hasFragment ||
      RegExp(r'[\x00- \x7f\\]').hasMatch(url) ||
      url.length > 1024 ||
      u.scheme != 'https' &&
          !(u.scheme == 'http' &&
              ['localhost', '127.0.0.1', '::1'].contains(u.host))) {
    throw const FormatException('请使用 HTTPS 地址。HTTP 仅允许本机回环地址。请勿把密钥放入网址。');
  }
  if (u.path.isEmpty) return '$url/v1';
  return url.replaceFirst(RegExp(r'/(chat/completions|responses|models)$'), '');
}

class ModelProfile {
  const ModelProfile({
    this.enabled = false,
    this.mode = 'chat',
    this.base = '',
    this.model = '',
    this.hasKey = false,
  });
  final bool enabled, hasKey;
  final String mode, base, model;
  String get name => enabled
      ? (mode == 'chat' ? 'Chat Completions' : 'Responses')
      : 'OpenAI 官方';
  String get host => enabled ? Uri.parse(base).host : 'OpenAI';
  factory ModelProfile.from(Map? v) => ModelProfile(
    enabled: v?['enabled'] == true,
    mode: v?['mode'] ?? 'chat',
    base: v?['base'] ?? '',
    model: v?['model'] ?? '',
    hasKey: v?['hasKey'] == true,
  );
  static Future<ModelProfile> read() async =>
      ModelProfile.from(await _channel.invokeMapMethod('profile'));
}

class ProfileDialog extends StatefulWidget {
  const ProfileDialog({
    super.key,
    required this.value,
    required this.connected,
  });
  final ModelProfile value;
  final bool connected;
  @override
  State<ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<ProfileDialog> {
  final secret = TextEditingController();
  late final url = TextEditingController(
    text: widget.value.base.isEmpty
        ? 'https://apifuli.com/v1'
        : widget.value.base,
  );
  late final model = TextEditingController(text: widget.value.model);
  late String mode = widget.value.enabled ? widget.value.mode : 'official';
  bool busy = false, clear = false;
  String info = '', error = '';
  List<String> names = [];
  bool get canReuse =>
      widget.value.hasKey &&
      widget.value.base == url.text.trim() &&
      !clear &&
      secret.text.isEmpty;
  @override
  void dispose() {
    secret.clear();
    secret.dispose();
    model.dispose();
    url.dispose();
    super.dispose();
  }

  void edited(String _) {
    setState(() {
      names = [];
      error = '';
      info = '';
    });
  }

  Map<String, Object> data() {
    if (mode == 'official') return {'enabled': false};
    return {
      'enabled': true,
      'mode': mode,
      'base': normalizeBase(url.text),
      'model': model.text.trim(),
      'key': secret.text.trim(),
      'reuse': canReuse,
    };
  }

  Future<bool> confirm(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(detail)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _act({bool probe = false, bool forget = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
      info = '';
    });
    try {
      final d = forget ? <String, Object>{'forget': true} : data();
      if (probe) {
        if (widget.value.base != d['base'] &&
            secret.text.isNotEmpty &&
            !await confirm(
              '向该服务读取模型？',
              '将使用输入的密钥访问\n${d["base"]}/models\n\n不会发送项目文件或对话。',
            ))
          return;
        final text = await _channel.invokeMethod<String>('probe', d);
        if (!mounted) return;
        final v = jsonDecode(text!) as Map;
        if (v['error'] != null) {
          error = v['error'].toString();
          return;
        }
        names = (v['models'] as List).cast<String>();
        final status = v['status'];
        if (status == 200) {
          info = '${v['ms']} ms · ${names.length} 个模型。列表可读，推理权限仍需对话验证。';
          if (names.isNotEmpty) await choose();
        } else {
          error = switch (status) {
            401 || 403 => 'HTTP $status · 请检查密钥和模型权限。',
            404 || 405 => 'HTTP $status · 服务未提供模型列表，可手填模型 ID。',
            429 => 'HTTP 429 · 服务限流，请稍后重试。',
            _ => 'HTTP $status · 请核对基础地址或稍后重试。',
          };
        }
        return;
      }
      if (forget) {
        if (!await confirm('移除自定义配置？', '将清除已保存的地址、模型和密钥，切回官方登录。项目与历史会话保留在平板。'))
          return;
      } else if (d['enabled'] == true) {
        if (model.text.trim().isEmpty) {
          error = '请输入模型 ID 或从列表中选择。';
          return;
        }
        if (!await confirm(
          '启用自定义模型服务？',
          '${d["base"]}\n${model.text.trim()}\n\n发送消息时，这项服务会收到提示词、引用内容及工具回执，可能产生费用。仅使用可信地址。切换后将打开新对话。',
        ))
          return;
      }
      if (!mounted) return;
      final result = await _channel.invokeMapMethod('saveProfile', d);
      if (mounted) Navigator.pop(context, ModelProfile.from(result));
    } on PlatformException catch (e) {
      error = e.message ?? '无法更新服务';
    } on FormatException catch (e) {
      error = e.message.startsWith('请使用') ? e.message : '服务返回了无效数据';
    } catch (_) {
      error = '连接失败，请检查服务配置。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> choose() async {
    String query = '';
    final result = await showDialog<String>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (ctx, up) {
          final found = names
              .where((n) => n.toLowerCase().contains(query.toLowerCase()))
              .toList();
          return AlertDialog(
            title: const Text('选择模型'),
            content: SizedBox(
              width: 420,
              height: 390,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      hintText: '筛选模型',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) => up(() => query = value),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: found.length,
                      itemBuilder: (_, i) => ListTile(
                        dense: true,
                        title: Text(found[i]),
                        onTap: () => Navigator.pop(d, found[i]),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d),
                child: const Text('取消'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && result != null) setState(() => model.text = result);
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        title: const Text('模型服务'),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 7,
                  runSpacing: 4,
                  children: [
                    for (final option in [
                      ('official', 'OpenAI 官方'),
                      ('chat', 'Chat Completions'),
                      ('responses', 'Responses'),
                    ])
                      ChoiceChip(
                        label: Text(option.$2),
                        selected: mode == option.$1,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                mode = option.$1;
                                error = '';
                                info = '';
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: 15),
                if (mode == 'official') ...[
                  const Text(
                    '使用 Codex CLI 的 ChatGPT 设备码或官方 API 密钥登录。官方账号与自定义服务分别使用独立的会话目录。',
                  ),
                  if (!widget.value.enabled)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                        '配置第三方接口时，请选择上方的 Chat Completions 或 Responses。',
                      ),
                    ),
                ] else ...[
                  TextField(
                    controller: url,
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.url,
                    onChanged: edited,
                    decoration: const InputDecoration(
                      labelText: '基础地址 · Base URL',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    mode == 'chat'
                        ? '请求路径  /chat/completions'
                        : '请求路径  /responses',
                    style: TextStyle(color: c.onSurfaceVariant, fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: secret,
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    obscureText: true,
                    keyboardType: TextInputType.visiblePassword,
                    onChanged: edited,
                    decoration: InputDecoration(
                      labelText: canReuse ? 'API 密钥 · 已保存在本机，留空沿用' : 'API 密钥',
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.key_outlined),
                    ),
                  ),
                  if (widget.value.hasKey &&
                      widget.value.base == url.text.trim() &&
                      secret.text.isEmpty)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: clear,
                      onChanged: busy
                          ? null
                          : (v) => setState(() => clear = v == true),
                      title: const Text('清除原有密钥，使用无密钥服务'),
                    ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: model,
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: '模型 ID',
                      border: const OutlineInputBorder(),
                      suffixIcon: names.isNotEmpty
                          ? IconButton(
                              onPressed: busy ? null : choose,
                              icon: const Icon(Icons.unfold_more),
                            )
                          : null,
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.cloud_sync_outlined, size: 17),
                    label: Text(
                      widget.connected ? '读取模型列表' : '连接 Ubuntu 后可读取模型列表',
                    ),
                    onPressed: widget.connected && !busy
                        ? () => _act(probe: true)
                        : null,
                  ),
                  if (info.isNotEmpty)
                    Text(
                      info,
                      style: TextStyle(color: c.primary, fontSize: 12),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    '需支持流式回复和函数调用。自定义密钥由 Android Keystore 管理的密钥加密，保存在此平板。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.55,
                      color: c.onSurfaceVariant,
                    ),
                  ),
                ],
                if (widget.value.base.isNotEmpty)
                  TextButton(
                    onPressed: busy ? null : () => _act(forget: true),
                    child: Text('移除自定义配置', style: TextStyle(color: c.error)),
                  ),
                if (busy) const LinearProgressIndicator(),
                if (error.isNotEmpty)
                  Text(error, style: TextStyle(color: c.error)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: busy ? null : () => _act(),
            child: Text(mode == 'official' ? '使用官方服务' : '保存并启用'),
          ),
        ],
      ),
    );
  }
}
