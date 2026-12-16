import 'dart:async';

import 'package:flutter/material.dart';

import 'knowledge_services.dart';

class KnowledgeSettingsScreen extends StatefulWidget {
  const KnowledgeSettingsScreen({super.key});

  @override
  State<KnowledgeSettingsScreen> createState() =>
      _KnowledgeSettingsScreenState();
}

class _KnowledgeSettingsScreenState extends State<KnowledgeSettingsScreen> {
  final _address = TextEditingController();
  final _model = TextEditingController();
  final _key = TextEditingController();
  KnowledgePreferences? _settings;
  KnowledgeAi? _connection;
  bool _installed = false;
  bool _testing = false;
  bool _changedKey = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    KnowledgeDevice.listen();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final settings = await KnowledgeDevice.preferences();
      final installed = await KnowledgeDevice.installed();
      if (!mounted) return;
      setState(() {
        _address.text = settings.address;
        _model.text = settings.model;
        _installed = installed;
        _settings = settings;
      });
    } catch (_) {
      if (mounted) setState(() => _message = '暂时无法读取知识纸片设置');
    }
  }

  @override
  void dispose() {
    _connection?.cancel();
    _address.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _update(void Function(KnowledgePreferences value) change) async {
    final settings = _settings!;
    setState(() => change(settings));
    try {
      await KnowledgeDevice.savePreferences(settings);
    } catch (_) {
      if (mounted) setState(() => _message = '设置保存失败，请重试');
    }
  }

  void _configurationChanged() {
    _connection?.cancel();
    unawaited(
      _update(
        (value) => value
          ..address = _address.text.trim()
          ..model = _model.text.trim()
          ..tested = false
          ..aiEnabled = false,
      ),
    );
  }

  Future<void> _test() async {
    final settings = _settings!;
    final draft = KnowledgePreferences.from(settings.toJson());
    final client = KnowledgeAi();
    _connection = client;
    setState(() {
      _testing = true;
      _message = null;
    });
    try {
      final secret = _changedKey
          ? _key.text
          : await KnowledgeDevice.readKey(draft);
      await client.test(draft, secret);
      if (!mounted ||
          draft.address != settings.address ||
          draft.model != settings.model ||
          draft.provider != settings.provider) {
        return;
      }
      if (_changedKey) await KnowledgeDevice.writeKey(draft, secret);
      if (!mounted) return;
      _changedKey = false;
      _key.clear();
      await _update((value) => value.tested = true);
      if (mounted) setState(() => _message = '连接测试成功');
    } catch (error) {
      if (mounted) {
        setState(
          () => _message = error is FormatException
              ? error.message
              : '连接失败，请检查地址、模型和密钥',
        );
      }
    } finally {
      client.cancel();
      if (mounted) {
        setState(() {
          _testing = false;
          _connection = null;
        });
      }
    }
  }

  Future<void> _download() async {
    try {
      await KnowledgeDevice.download();
      if (!mounted) return;
      setState(() {
        _installed = true;
        _message = '模型已校验并可以使用';
      });
    } catch (error) {
      if (mounted) setState(() => _message = '模型下载未完成，可以重新下载');
    }
  }

  Future<void> _remove() async {
    try {
      await KnowledgeDevice.uninstall();
      if (mounted) {
        setState(() {
          _installed = false;
          _message = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _message = '无法卸载模型，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(title: const Text('知识纸片')),
      body: settings == null
          ? Center(
              child: _message == null
                  ? const CircularProgressIndicator()
                  : Text(_message!),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SwitchListTile(
                  title: const Text('本地语义增强'),
                  subtitle: const Text('下载后可离线理解查询，模型约 24 MB'),
                  value: settings.semantic,
                  onChanged: (value) =>
                      _update((settings) => settings.semantic = value),
                ),
                ValueListenableBuilder(
                  valueListenable: KnowledgeDevice.downloadProgress,
                  builder: (context, progress, _) => ListTile(
                    title: Text(
                      progress != null
                          ? '下载模型 $progress%'
                          : _installed
                          ? '本地模型已安装'
                          : '未安装本地模型',
                    ),
                    subtitle: progress == null
                        ? null
                        : LinearProgressIndicator(value: progress / 100),
                    trailing: progress == null
                        ? TextButton(
                            onPressed: _installed ? _remove : _download,
                            child: Text(_installed ? '卸载' : '下载'),
                          )
                        : TextButton(
                            onPressed: () => KnowledgeDevice.channel
                                .invokeMethod<void>('cancelModel'),
                            child: const Text('取消'),
                          ),
                  ),
                ),
                SwitchListTile(
                  title: const Text('自动放入已有分支'),
                  subtitle: const Text('仅在原文唯一精确命中已有术语时生效'),
                  value: settings.automaticPlacement,
                  onChanged: (value) => _update(
                    (settings) => settings.automaticPlacement = value,
                  ),
                ),
                ListTile(
                  title: const Text('记录后整理'),
                  trailing: DropdownButton<String>(
                    value: settings.behavior,
                    items: [
                      const DropdownMenuItem(
                        value: 'manual',
                        child: Text('仅手动'),
                      ),
                      const DropdownMenuItem(
                        value: 'local',
                        child: Text('仅本地建议'),
                      ),
                      DropdownMenuItem(
                        value: 'auto',
                        enabled: settings.canRequest,
                        child: const Text('自动请求 AI'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        _update((settings) => settings.behavior = value);
                      }
                    },
                  ),
                ),
                const Divider(),
                SwitchListTile(
                  title: const Text('大模型整理'),
                  subtitle: const Text(
                    '启用后，整理请求会向所选服务发送原文、候选路径和相关摘录。自动请求仅处理本机新记录。',
                  ),
                  value: settings.aiEnabled,
                  onChanged: settings.tested
                      ? (value) =>
                            _update((settings) => settings.aiEnabled = value)
                      : null,
                ),
                DropdownButtonFormField<String>(
                  initialValue: settings.provider,
                  decoration: const InputDecoration(labelText: '服务'),
                  items: const [
                    DropdownMenuItem(value: 'openai', child: Text('OpenAI 兼容')),
                    DropdownMenuItem(
                      value: 'deepseek',
                      child: Text('DeepSeek'),
                    ),
                    DropdownMenuItem(value: 'ollama', child: Text('Ollama')),
                  ],
                  onChanged: _testing
                      ? null
                      : (provider) {
                          if (provider == null) return;
                          if (provider == 'deepseek') {
                            _address.text = 'https://api.deepseek.com/v1';
                            _model.text = 'deepseek-flash';
                          }
                          if (provider == 'ollama') {
                            _address.text = 'http://127.0.0.1:11434';
                          }
                          settings.provider = provider;
                          _configurationChanged();
                        },
                ),
                TextField(
                  controller: _address,
                  enabled: !_testing,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: '服务地址'),
                  onChanged: (_) => _configurationChanged(),
                ),
                TextField(
                  controller: _model,
                  enabled: !_testing,
                  decoration: const InputDecoration(labelText: '模型名'),
                  onChanged: (_) => _configurationChanged(),
                ),
                TextField(
                  controller: _key,
                  enabled: !_testing,
                  obscureText: true,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '密钥',
                    hintText: '填写新的密钥或留空沿用已保存的密钥',
                  ),
                  onChanged: (_) {
                    _changedKey = true;
                    _configurationChanged();
                  },
                ),
                Row(
                  children: [
                    FilledButton(
                      onPressed: _testing ? null : _test,
                      child: Text(_testing ? '正在测试…' : '测试连接'),
                    ),
                    const SizedBox(width: 12),
                    TextButton(
                      onPressed: _testing
                          ? null
                          : () async {
                              try {
                                await KnowledgeDevice.writeKey(settings, '');
                                if (!mounted) return;
                                _key.clear();
                                _changedKey = false;
                                _configurationChanged();
                              } catch (_) {
                                if (mounted) {
                                  setState(() => _message = '无法清除密钥，请重试');
                                }
                              }
                            },
                      child: const Text('清除密钥'),
                    ),
                  ],
                ),
                if (_message case final message?) Text(message),
              ],
            ),
    );
  }
}
