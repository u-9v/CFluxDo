import 'dart:convert';

/// 一个 MCP 工具定义。
class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;
  final Future<Object?> Function(Map<String, dynamic> args) handler;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
  };
}

/// 工具执行失败时抛出，服务端会转成 MCP 的 isError 结果。
class McpToolException implements Exception {
  McpToolException(this.message, {this.data});

  final String message;
  final Object? data;

  @override
  String toString() => message;
}

String mcpJson(Object? value) {
  try {
    return const JsonEncoder.withIndent('  ').convert(value);
  } catch (_) {
    return value.toString();
  }
}
