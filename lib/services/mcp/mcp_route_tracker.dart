import 'package:flutter/material.dart';

/// MCP 可读的应用状态（目前只有当前底部 tab）。
abstract final class McpAppState {
  static String currentTab = 'home';
}

/// 记录当前 Navigator 路由，供 MCP 的 status / 自动化工具读取。
///
/// 项目没有命名路由，页面通常直接 push MaterialPageRoute。这里退化为
/// `settings.name ?? runtimeType`，足够让 AI 知道当前在哪一类页面。
final McpRouteTracker mcpRouteTracker = McpRouteTracker();

class McpRouteTracker extends NavigatorObserver {
  static String current = 'home';
  static final List<String> stack = <String>['home'];

  static String _name(Route<dynamic>? route) {
    if (route == null) return 'unknown';
    final name = route.settings.name;
    if (name != null && name.isNotEmpty) return name;
    return route.runtimeType.toString();
  }

  static void _sync() {
    current = stack.isEmpty ? 'unknown' : stack.last;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    stack.add(_name(route));
    _sync();
    super.didPush(route, previousRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (stack.isNotEmpty) stack.removeLast();
    _sync();
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final name = _name(route);
    final index = stack.lastIndexOf(name);
    if (index > 0) stack.removeAt(index);
    _sync();
    super.didRemove(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (stack.isNotEmpty) stack.removeLast();
    stack.add(_name(newRoute));
    _sync();
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }
}
