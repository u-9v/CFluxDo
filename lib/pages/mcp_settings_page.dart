import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/theme_provider.dart';
import '../services/local_notification_service.dart' show navigatorKey;
import '../services/mcp/mcp_server.dart';

/// MCP 服务设置页：开关、端口、令牌、连接命令与实时状态。
///
/// 默认只监听 127.0.0.1，必须通过 adb forward（或同机端口转发）访问。
class McpSettingsPage extends ConsumerStatefulWidget {
  const McpSettingsPage({super.key});

  @override
  ConsumerState<McpSettingsPage> createState() => _McpSettingsPageState();
}

class _McpSettingsPageState extends ConsumerState<McpSettingsPage> {
  late final TextEditingController _portController;
  late final TextEditingController _tokenController;
  bool _enabled = true;
  bool _saving = false;
  String? _message;

  bool get _isZh =>
      Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(sharedPreferencesProvider);
    _enabled = prefs.getBool(McpServerRuntime.enabledKey) ?? true;
    _portController = TextEditingController(
      text: '${prefs.getInt(McpServerRuntime.portKey) ?? McpServerRuntime.defaultPort}',
    );
    _tokenController = TextEditingController(
      text: prefs.getString(McpServerRuntime.tokenKey) ??
          McpServerRuntime.defaultToken,
    );
  }

  @override
  void dispose() {
    _portController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final port = int.tryParse(_portController.text.trim());
    if (port == null || port < 1024 || port > 65535) {
      setState(() => _message = _isZh ? '端口需在 1024~65535' : 'Port must be 1024~65535');
      return;
    }
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      setState(() => _message = _isZh ? '令牌不能为空' : 'Token cannot be empty');
      return;
    }
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      await McpServerRuntime.instance.configure(
        enabled: _enabled,
        port: port,
        token: token,
        container: ProviderScope.containerOf(context, listen: false),
        navigatorKey: navigatorKey,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _message = _isZh ? '已保存' : 'Saved';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _message = '${_isZh ? '保存失败' : 'Save failed'}: $error';
      });
    }
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_isZh ? '已复制' : 'Copied')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final port = int.tryParse(_portController.text.trim()) ??
        McpServerRuntime.defaultPort;
    final endpoint = 'http://127.0.0.1:$port/mcp';
    final forward = 'adb forward tcp:$port tcp:$port';

    return Scaffold(
      appBar: AppBar(title: Text(_isZh ? 'MCP 服务' : 'MCP Server')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ValueListenableBuilder<McpServerStatus>(
                    valueListenable: McpServerRuntime.instance.status,
                    builder: (context, status, _) {
                      final color = status.running
                          ? Colors.green
                          : theme.colorScheme.error;
                      return Row(
                        children: [
                          Icon(Icons.circle, size: 12, color: color),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              status.running
                                  ? (_isZh ? '运行中' : 'Running')
                                  : (_isZh ? '未运行' : 'Stopped'),
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          if (status.running)
                            Text(
                              '127.0.0.1:${status.port}',
                              style: theme.textTheme.bodySmall,
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _isZh
                        ? 'MCP 只监听本机回环地址，需用 adb 端口转发访问。'
                        : 'MCP listens on loopback only; use adb port forwarding.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            value: _enabled,
            onChanged: (value) => setState(() => _enabled = value),
            title: Text(_isZh ? '启用 MCP 服务' : 'Enable MCP server'),
            subtitle: Text(
              _isZh
                  ? '关闭后 AI 无法连接；重新打开需保存'
                  : 'When off, AI clients cannot connect',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _portController,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: _isZh ? '监听端口' : 'Port',
              helperText: '1024~65535',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _tokenController,
            obscureText: true,
            decoration: InputDecoration(
              labelText: _isZh ? '访问令牌' : 'Bearer token',
              helperText: _isZh
                  ? '请求头 Authorization: Bearer <令牌>'
                  : 'Header: Authorization: Bearer <token>',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: const Icon(Icons.copy_rounded),
                onPressed: () => _copy(_tokenController.text.trim()),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_rounded),
            label: Text(_isZh ? '保存并重启服务' : 'Save and restart'),
          ),
          if (_message != null) ...[
            const SizedBox(height: 8),
            Text(
              _message!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ],
          const Divider(height: 32),
          Text(
            _isZh ? '连接信息' : 'Connection',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          _CopyRow(label: 'MCP URL', value: endpoint, onCopy: _copy),
          _CopyRow(label: 'adb forward', value: forward, onCopy: _copy),
          const SizedBox(height: 8),
          Text(
            _isZh
                ? '示例：\ncurl -s $endpoint \\\n  -H "Authorization: Bearer <令牌>" \\\n  -H "Content-Type: application/json" \\\n  -d \'{"jsonrpc":"2.0","id":1,"method":"tools/list"}\''
                : 'Example:\ncurl -s $endpoint \\\n  -H "Authorization: Bearer <token>" \\\n  -H "Content-Type: application/json" \\\n  -d \'{"jsonrpc":"2.0","id":1,"method":"tools/list"}\'',
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _isZh
                ? '提示：MCP 工具支持状态读取、UI 快照/点击/输入、导航、设置、字号统一、'
                    '热更新与 APK OTA。详见工具列表。'
                : 'Tools cover status, UI snapshot/tap/input, navigation, settings, '
                    'font unification, hot update and APK OTA.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _CopyRow extends StatelessWidget {
  const _CopyRow({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final Future<void> Function(String) onCopy;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () => onCopy(value),
          ),
        ],
      ),
    );
  }
}
