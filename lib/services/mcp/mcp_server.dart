import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';
import 'mcp_hot_update.dart';
import 'mcp_tools.dart';
import 'mcp_types.dart';

/// MCP 服务运行状态，供设置页和 MCP 自己的 status 工具读取。
class McpServerStatus {
  const McpServerStatus({
    required this.running,
    this.port,
    this.error,
    this.startedAt,
  });

  final bool running;
  final int? port;
  final String? error;
  final DateTime? startedAt;

  Map<String, Object?> toJson() => {
    'running': running,
    'port': port,
    if (error != null) 'error': error,
    if (startedAt != null) 'started_at': startedAt!.toIso8601String(),
  };
}

/// 应用内 MCP 服务（Streamable HTTP 兼容的 JSON-RPC 端点）。
///
/// - 默认只监听 127.0.0.1，配合 `adb forward tcp:8765 tcp:8765` 使用；
/// - 所有请求必须带 `Authorization: Bearer <token>`；
/// - 工具列表见 [McpTools]。
class McpServerRuntime {
  McpServerRuntime._();

  static final McpServerRuntime instance = McpServerRuntime._();

  static const String defaultToken = 'cfluxdo-mcp';
  static const int defaultPort = 19000;
  static const String enabledKey = 'pref_mcp_enabled';
  static const String portKey = 'pref_mcp_port';
  static const String tokenKey = 'pref_mcp_token';

  final ValueNotifier<McpServerStatus> status =
      ValueNotifier<McpServerStatus>(
        const McpServerStatus(running: false),
      );

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;
  ProviderContainer? _container;
  McpTools? _tools;
  SharedPreferences? _prefs;
  String _token = defaultToken;
  int _port = defaultPort;
  String _version = 'unknown';
  bool _starting = false;
  bool _bootstrapped = false;

  bool get isRunning => _server != null;

  Future<void> bootstrap({
    required ProviderContainer container,
    required GlobalKey<NavigatorState> navigatorKey,
  }) async {
    if (_bootstrapped) return;
    _bootstrapped = true;
    await start(container: container, navigatorKey: navigatorKey);
    await McpHotUpdateService(
      container: container,
      navigatorKey: navigatorKey,
    ).applyPersisted();
  }

  Future<void> start({
    required ProviderContainer container,
    required GlobalKey<NavigatorState> navigatorKey,
  }) async {
    if (_starting) return;
    if (_server != null && identical(_container, container)) return;
    _starting = true;
    try {
      _container = container;
      _prefs = container.read(sharedPreferencesProvider);
      final enabled = _prefs?.getBool(enabledKey) ?? true;
      if (!enabled) {
        status.value = const McpServerStatus(
          running: false,
          error: 'MCP 服务已在设置中关闭',
        );
        return;
      }
      _port = _prefs?.getInt(portKey) ?? defaultPort;
      _token = (_prefs?.getString(tokenKey) ?? defaultToken).trim();
      if (_token.isEmpty) _token = defaultToken;
      final packageInfo = await PackageInfo.fromPlatform();
      _version = '${packageInfo.version}+${packageInfo.buildNumber}';
      _tools = McpTools(container: container, navigatorKey: navigatorKey);
      await _restart();
    } finally {
      _starting = false;
    }
  }

  Future<void> configure({
    bool? enabled,
    int? port,
    String? token,
    required ProviderContainer container,
    required GlobalKey<NavigatorState> navigatorKey,
  }) async {
    final prefs = container.read(sharedPreferencesProvider);
    if (enabled != null) await prefs.setBool(enabledKey, enabled);
    if (port != null) {
      final clamped = port.clamp(1024, 65535);
      await prefs.setInt(portKey, clamped);
    }
    if (token != null && token.trim().isNotEmpty) {
      await prefs.setString(tokenKey, token.trim());
    }
    // 未传参数时从持久化值重新读取，保证 MCP 内部改端口/令牌后重启也生效。
    _port = prefs.getInt(portKey) ?? defaultPort;
    _token = (prefs.getString(tokenKey) ?? defaultToken).trim();
    if (_token.isEmpty) _token = defaultToken;
    final effectiveEnabled = enabled ?? prefs.getBool(enabledKey) ?? true;
    if (!effectiveEnabled) {
      await stop();
      return;
    }
    _container = container;
    _prefs = prefs;
    _tools = McpTools(container: container, navigatorKey: navigatorKey);
    await _restart();
  }

  Future<void> _restart() async {
    await _closeServer();
    final tools = _tools;
    if (tools == null) return;
    try {
      final server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        _port,
        shared: false,
      );
      server.autoCompress = true;
      _server = server;
      _subscription = server.listen(
        (request) => unawaited(_handle(request)),
        onError: (Object error, StackTrace stack) {
          _setError('MCP 连接错误: $error');
        },
      );
      status.value = McpServerStatus(
        running: true,
        port: _port,
        startedAt: DateTime.now(),
      );
      developer.log(
        'MCP listening on http://127.0.0.1:$_port/mcp',
        name: 'cfluxdo.mcp',
      );
    } on SocketException catch (error) {
      _setError('监听 127.0.0.1:$_port 失败: ${error.message}');
    } catch (error) {
      _setError('启动 MCP 服务失败: $error');
    }
  }

  Future<void> stop() async {
    await _closeServer();
    status.value = const McpServerStatus(running: false);
  }

  Future<void> _closeServer() async {
    final sub = _subscription;
    _subscription = null;
    await sub?.cancel();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  void _setError(String message) {
    developer.log(message, name: 'cfluxdo.mcp');
    status.value = McpServerStatus(
      running: false,
      port: _port,
      error: message,
    );
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers.set('Cache-Control', 'no-store');
      response.headers.set('Access-Control-Allow-Origin', '*');
      response.headers.set(
        'Access-Control-Allow-Headers',
        'authorization, content-type, mcp-protocol-version, mcp-session-id',
      );
      response.headers.set('Access-Control-Allow-Methods', 'POST, GET, OPTIONS');

      if (request.method == 'OPTIONS') {
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }

      if (request.method == 'GET' && request.uri.path == '/health') {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'ok': true,
            'app': 'cfluxdo',
            'version': _version,
            'mcp': status.value.toJson(),
            'tools': _tools?.all.length ?? 0,
          }),
        );
        await response.close();
        return;
      }

      if (request.method == 'GET') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set('Allow', 'POST, OPTIONS');
        response.write('Use POST /mcp for MCP JSON-RPC');
        await response.close();
        return;
      }

      if (request.method != 'POST') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set('Allow', 'POST, OPTIONS');
        await response.close();
        return;
      }

      if (!_authorized(request)) {
        response.statusCode = HttpStatus.unauthorized;
        response.headers.set('WWW-Authenticate', 'Bearer');
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32001, 'message': 'unauthorized'},
          }),
        );
        await response.close();
        return;
      }

      if (request.uri.path != '/mcp' && request.uri.path != '/') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final contentLength = request.contentLength;
      if (contentLength > 4 * 1024 * 1024) {
        response.statusCode = HttpStatus.requestEntityTooLarge;
        await response.close();
        return;
      }
      final raw = await utf8.decoder.bind(request).join();
      if (raw.trim().isEmpty) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } catch (error) {
        await _writeRpcError(response, null, -32700, 'Parse error: $error');
        return;
      }

      if (decoded is List) {
        final results = <Object?>[];
        var allNotifications = true;
        for (final item in decoded) {
          final result = await _dispatch(item);
          if (result != null) {
            results.add(result);
            allNotifications = false;
          }
        }
        if (allNotifications) {
          response.statusCode = HttpStatus.accepted;
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(results));
        await response.close();
        return;
      }

      final result = await _dispatch(decoded);
      if (result == null) {
        response.statusCode = HttpStatus.accepted;
        await response.close();
        return;
      }
      response.statusCode = HttpStatus.ok;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(result));
      await response.close();
    } catch (error, stack) {
      developer.log(
        'MCP request failed: $error\n$stack',
        name: 'cfluxdo.mcp',
      );
      try {
        response.statusCode = HttpStatus.internalServerError;
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32603, 'message': 'Internal error: $error'},
          }),
        );
        await response.close();
      } catch (_) {
        // 客户端可能已断开。
      }
    }
  }

  bool _authorized(HttpRequest request) {
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    if (auth != null && auth.toLowerCase().startsWith('bearer ')) {
      if (auth.substring(7).trim() == _token) return true;
    }
    final queryToken = request.uri.queryParameters['token'];
    return queryToken != null && queryToken == _token;
  }

  Future<Object?> _dispatch(Object? decoded) async {
    if (decoded is! Map) {
      return _rpcError(null, -32600, 'Invalid Request');
    }
    final message = decoded.cast<String, dynamic>();
    final id = message['id'];
    final method = message['method'];
    final isNotification = !message.containsKey('id');
    if (method is! String) {
      return isNotification ? null : _rpcError(id, -32600, 'Invalid Request');
    }

    if (isNotification) {
      // initialized / cancelled / progress 等通知不需要响应。
      return null;
    }

    switch (method) {
      case 'initialize':
        final params = message['params'];
        final requested = params is Map ? params['protocolVersion'] : null;
        return _rpcResult(id, {
          'protocolVersion': requested is String && requested.isNotEmpty
              ? requested
              : '2025-03-26',
          'capabilities': {
            'tools': {'listChanged': false},
            'resources': {'listChanged': false},
          },
          'serverInfo': {
            'name': 'cfluxdo-mcp',
            'title': 'CFluxDo MCP',
            'version': _version,
          },
          'instructions':
              'CFluxDo 应用内 MCP。可用状态/UI 快照/点击/输入/导航/设置/字号/热更新/OTA 工具。',
        });
      case 'ping':
        return _rpcResult(id, {});
      case 'tools/list':
        return _rpcResult(id, {
          'tools': [for (final tool in _tools?.all ?? const <McpTool>[]) tool.toJson()],
        });
      case 'tools/call':
        final params = message['params'];
        if (params is! Map) {
          return _rpcError(id, -32602, 'params must be an object');
        }
        final name = params['name'];
        if (name is! String) {
          return _rpcError(id, -32602, 'params.name is required');
        }
        final rawArgs = params['arguments'];
        final args = rawArgs is Map
            ? rawArgs.map((key, value) => MapEntry(key.toString(), value))
            : <String, dynamic>{};
        final tool = _tools?.find(name);
        if (tool == null) {
          return _rpcError(id, -32602, 'Unknown tool: $name');
        }
        try {
          final result = await tool.handler(args);
          return _rpcResult(id, {
            'content': [
              {'type': 'text', 'text': mcpJson(result)},
            ],
            'structuredContent': result,
            'isError': false,
          });
        } on McpToolException catch (error) {
          return _rpcResult(id, {
            'content': [
              {'type': 'text', 'text': error.message},
            ],
            'isError': true,
          });
        } catch (error, stack) {
          developer.log(
            'MCP tool $name failed: $error\n$stack',
            name: 'cfluxdo.mcp',
          );
          return _rpcResult(id, {
            'content': [
              {'type': 'text', 'text': '工具执行失败: $error'},
            ],
            'isError': true,
          });
        }
      case 'resources/list':
        return _rpcResult(id, {'resources': <Object?>[]});
      case 'prompts/list':
        return _rpcResult(id, {'prompts': <Object?>[]});
      default:
        return _rpcError(id, -32601, 'Method not found: $method');
    }
  }

  Map<String, Object?> _rpcResult(Object? id, Object? result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  Map<String, Object?> _rpcError(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  Future<void> _writeRpcError(
    HttpResponse response,
    Object? id,
    int code,
    String message,
  ) async {
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(_rpcError(id, code, message)));
    await response.close();
  }
}
