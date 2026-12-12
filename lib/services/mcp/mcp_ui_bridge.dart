import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../local_notification_service.dart' show navigatorKey;
import 'mcp_route_tracker.dart';

/// 应用内 UI 自动化桥：语义树快照、点击、滑动、输入、截图。
///
/// 全部操作只落在本应用窗口内，不依赖 adb，也不碰系统输入法。MCP 服务
/// 直接调用这里的静态方法，因此 release 包同样可用（语义树通过
/// [SemanticsBinding.ensureSemantics] 主动开启）。
class McpUiBridge {
  McpUiBridge._();

  /// 包住整个 MaterialApp 的 RepaintBoundary，用于截图。
  static final GlobalKey rootBoundaryKey = GlobalKey(
    debugLabel: 'mcp-root-boundary',
  );

  static SemanticsHandle? _semanticsHandle;
  static List<_UiNode> _lastNodes = const [];
  static int _snapshotSeq = 0;
  static int _pointerSeq = 9000;

  static void ensureSemantics() {
    _semanticsHandle ??= SemanticsBinding.instance.ensureSemantics();
  }

  static SemanticsOwner? get _owner =>
      WidgetsBinding.instance.pipelineOwner.semanticsOwner;

  static Map<String, Object?> snapshot({
    bool includeScreenshot = false,
    int maxNodes = 160,
  }) {
    ensureSemantics();
    final owner = _owner;
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) {
      return {
        'ok': false,
        'error': '语义树尚未就绪，请稍后重试',
        'route': _route,
      };
    }

    final nodes = <_UiNode>[];
    final rootRect = _globalRect(root);
    void walk(SemanticsNode node) {
      final data = node.getSemanticsData();
      final rect = _globalRect(node);
      final label = _clean(data.label);
      final value = _clean(data.value);
      final hint = _clean(data.hint);
      final tooltip = _clean(data.tooltip);
      final actions = _actionsOf(data);
      final flags = _flagsOf(data);
      final interesting =
          label.isNotEmpty ||
          value.isNotEmpty ||
          hint.isNotEmpty ||
          tooltip.isNotEmpty ||
          actions.isNotEmpty ||
          flags.contains('textField') ||
          flags.contains('button');
      if (interesting &&
          rect.width > 0 &&
          rect.height > 0 &&
          rect.overlaps(rootRect)) {
        nodes.add(
          _UiNode(
            snapshotId: nodes.length + 1,
            semanticsId: node.id,
            label: label,
            value: value,
            hint: hint,
            tooltip: tooltip,
            rect: rect,
            actions: actions,
            flags: flags,
            depth: _depth(node),
          ),
        );
      }
      node.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    walk(root);
    nodes.sort((a, b) {
      final byTop = a.rect.top.compareTo(b.rect.top);
      if (byTop != 0) return byTop;
      return a.rect.left.compareTo(b.rect.left);
    });
    final limited = nodes.take(maxNodes.clamp(1, 400).toInt()).toList(growable: false);
    _lastNodes = limited;
    _snapshotSeq += 1;

    final result = <String, Object?>{
      'ok': true,
      'snapshot_id': _snapshotSeq,
      'route': _route,
      'screen': {
        'width': rootRect.width,
        'height': rootRect.height,
      },
      'node_count': nodes.length,
      'returned': limited.length,
      'nodes': [
        for (final node in limited)
          {
            'node_id': node.snapshotId,
            'label': node.label,
            'value': node.value,
            'hint': node.hint,
            'tooltip': node.tooltip,
            'role': node.role,
            'bounds': {
              'left': _round(node.rect.left),
              'top': _round(node.rect.top),
              'right': _round(node.rect.right),
              'bottom': _round(node.rect.bottom),
            },
            'center': {
              'x': _round(node.rect.center.dx),
              'y': _round(node.rect.center.dy),
            },
            'actions': node.actions,
            'flags': node.flags,
            'depth': node.depth,
          },
      ],
    };
    if (includeScreenshot) {
      // 截图是异步的，调用方应使用 screenshot() 单独取；这里只给提示，
      // 避免把 snapshot 变成 Future 后破坏同步调用点。
      result['screenshot'] = 'use cfluxdo_ui_screenshot';
    }
    return result;
  }

  static Future<Map<String, Object?>> screenshot({
    double pixelRatio = 0.75,
  }) async {
    final context = rootBoundaryKey.currentContext;
    final boundary = context?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) {
      return {'ok': false, 'error': '截图边界尚未挂载'};
    }
    final ratio = pixelRatio.clamp(0.2, 2.0).toDouble();
    final image = await boundary.toImage(pixelRatio: ratio);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        return {'ok': false, 'error': 'PNG 编码失败'};
      }
      return {
        'ok': true,
        'mime': 'image/png',
        'width': image.width,
        'height': image.height,
        'pixel_ratio': ratio,
        'base64': base64Encode(byteData.buffer.asUint8List()),
      };
    } finally {
      image.dispose();
    }
  }

  static Future<Map<String, Object?>> tap({
    int? nodeId,
    String? text,
    double? x,
    double? y,
    bool longPress = false,
  }) async {
    ensureSemantics();
    if (x != null && y != null) {
      await _pointerTap(Offset(x, y), longPress: longPress);
      return {'ok': true, 'via': 'coordinate', 'x': x, 'y': y};
    }

    final target = _resolveNode(nodeId: nodeId, text: text);
    if (target == null) {
      return {
        'ok': false,
        'error': '未找到目标节点，请先调用 cfluxdo_ui_snapshot',
        'route': _route,
      };
    }
    final owner = _owner;
    final action = longPress ? SemanticsAction.longPress : SemanticsAction.tap;
    if (owner != null && target.actions.contains(action.name)) {
      try {
        owner.performAction(target.semanticsId, action);
        await Future<void>.delayed(const Duration(milliseconds: 280));
        return {
          'ok': true,
          'via': 'semantics',
          'node_id': target.snapshotId,
          'label': target.label,
          'route': _route,
        };
      } catch (_) {
        // 语义节点在界面切换时可能失效，退回坐标点击。
      }
    }
    await _pointerTap(target.rect.center, longPress: longPress);
    return {
      'ok': true,
      'via': 'pointer',
      'node_id': target.snapshotId,
      'label': target.label,
      'x': _round(target.rect.center.dx),
      'y': _round(target.rect.center.dy),
      'route': _route,
    };
  }

  static Future<Map<String, Object?>> swipe({
    required double startX,
    required double startY,
    required double endX,
    required double endY,
    int durationMs = 300,
  }) async {
    final pointer = _nextPointer();
    final binding = GestureBinding.instance;
    final steps = (durationMs / 16).clamp(4, 40).round();
    binding.handlePointerEvent(
      PointerDownEvent(
        pointer: pointer,
        position: Offset(startX, startY),
        kind: PointerDeviceKind.touch,
      ),
    );
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      final p = Offset(
        startX + (endX - startX) * t,
        startY + (endY - startY) * t,
      );
      binding.handlePointerEvent(
        PointerMoveEvent(
          pointer: pointer,
          position: p,
          kind: PointerDeviceKind.touch,
        ),
      );
      await Future<void>.delayed(Duration(milliseconds: durationMs ~/ steps));
    }
    binding.handlePointerEvent(
      PointerUpEvent(
        pointer: pointer,
        position: Offset(endX, endY),
        kind: PointerDeviceKind.touch,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 260));
    return {
      'ok': true,
      'from': {'x': startX, 'y': startY},
      'to': {'x': endX, 'y': endY},
      'route': _route,
    };
  }

  static Future<Map<String, Object?>> inputText({
    required String text,
    int? nodeId,
    String? textMatch,
  }) async {
    ensureSemantics();
    _UiNode? target;
    if (nodeId != null || (textMatch != null && textMatch.isNotEmpty)) {
      target = _resolveNode(nodeId: nodeId, text: textMatch);
      if (target != null) {
        await _pointerTap(target.rect.center);
        await Future<void>.delayed(const Duration(milliseconds: 420));
      }
    }

    final focused = _findFocusedTextField();
    if (focused != null) {
      final data = focused.node.getSemanticsData();
      final owner = _owner;
      if (owner != null && data.hasAction(SemanticsAction.setText)) {
        owner.performAction(focused.node.id, SemanticsAction.setText, text);
        await Future<void>.delayed(const Duration(milliseconds: 180));
        return {
          'ok': true,
          'method': 'setText',
          'label': _clean(data.label),
          'value': _clean(focused.node.getSemanticsData().value),
          'route': _route,
        };
      }
      if (owner != null && data.hasAction(SemanticsAction.paste)) {
        await Clipboard.setData(ClipboardData(text: text));
        owner.performAction(focused.node.id, SemanticsAction.paste);
        await Future<void>.delayed(const Duration(milliseconds: 180));
        return {
          'ok': true,
          'method': 'paste',
          'label': _clean(data.label),
          'value': _clean(focused.node.getSemanticsData().value),
          'route': _route,
        };
      }
    }

    // 很多 Flutter 输入框（自定义搜索栏等）没有暴露 setText/paste 语义动作。
    // 直接找到 EditableText，聚焦后写 controller，绕开系统输入法。
    final editable = _findEditableText(focusedOnly: true) ??
        _findEditableText(focusedOnly: false);
    if (editable != null) {
      editable.widget.focusNode.requestFocus();
      await Future<void>.delayed(const Duration(milliseconds: 140));
      final value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      editable.userUpdateTextEditingValue(value, null);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      return {
        'ok': true,
        'method': 'editableText',
        'label': editable.widget.controller.text,
        'value': editable.widget.controller.text,
        'route': _route,
      };
    }

    return {
      'ok': false,
      'error': '没有找到可写入的输入框；请先 tap 输入框，或传 node_id/text_match',
      'route': _route,
    };
  }

  static EditableTextState? _findEditableText({required bool focusedOnly}) {
    EditableTextState? first;
    EditableTextState? focused;
    void visit(Element element) {
      if (element is StatefulElement && element.state is EditableTextState) {
        final state = element.state as EditableTextState;
        first ??= state;
        if (state.widget.focusNode.hasFocus) focused = state;
      }
      element.visitChildren(visit);
    }

    final root = WidgetsBinding.instance.rootElement;
    root?.visitChildren(visit);
    return focusedOnly ? focused : (focused ?? first);
  }

  static Future<Map<String, Object?>> back() async {
    final navigator = navigatorKey.currentState;
    if (navigator == null) {
      return {'ok': false, 'error': 'Navigator 尚未就绪'};
    }
    final popped = await navigator.maybePop();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    return {'ok': true, 'popped': popped, 'route': _route};
  }

  static Future<Map<String, Object?>> scroll({
    required double x,
    required double y,
    required double deltaY,
    int durationMs = 260,
  }) async {
    final start = Offset(x, y);
    final end = Offset(x, (y - deltaY).clamp(1.0, 10000.0));
    return swipe(
      startX: start.dx,
      startY: start.dy,
      endX: end.dx,
      endY: end.dy,
      durationMs: durationMs,
    );
  }

  static _UiNode? _resolveNode({int? nodeId, String? text}) {
    if (nodeId != null) {
      for (final node in _lastNodes) {
        if (node.snapshotId == nodeId) return node;
      }
    }
    if (text != null && text.trim().isNotEmpty) {
      final needle = text.trim();
      _UiNode? contains;
      for (final node in _lastNodes) {
        final haystack = '${node.label}\n${node.value}\n${node.tooltip}';
        if (haystack == needle) return node;
        contains ??= haystack.contains(needle) ? node : null;
      }
      return contains;
    }
    return null;
  }

  static _FocusedField? _findFocusedTextField() {
    final root = _owner?.rootSemanticsNode;
    if (root == null) return null;
    _FocusedField? firstTextField;
    _FocusedField? focused;
    void walk(SemanticsNode node) {
      final data = node.getSemanticsData();
      final isTextField = data.hasFlag(SemanticsFlag.isTextField);
      if (isTextField && firstTextField == null) {
        firstTextField = _FocusedField(node);
      }
      if (isTextField && data.hasFlag(SemanticsFlag.isFocused)) {
        focused = _FocusedField(node);
      }
      node.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    walk(root);
    return focused ?? firstTextField;
  }

  static Future<void> _pointerTap(
    Offset position, {
    bool longPress = false,
  }) async {
    final pointer = _nextPointer();
    final binding = GestureBinding.instance;
    binding.handlePointerEvent(
      PointerDownEvent(
        pointer: pointer,
        position: position,
        kind: PointerDeviceKind.touch,
      ),
    );
    await Future<void>.delayed(
      Duration(milliseconds: longPress ? 650 : 80),
    );
    binding.handlePointerEvent(
      PointerUpEvent(
        pointer: pointer,
        position: position,
        kind: PointerDeviceKind.touch,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 220));
  }

  static int _nextPointer() => _pointerSeq++;

  static Rect _globalRect(SemanticsNode node) {
    var transform = node.transform ?? Matrix4.identity();
    var parent = node.parent;
    while (parent != null) {
      final parentTransform = parent.transform;
      if (parentTransform != null) {
        transform = parentTransform * transform;
      }
      parent = parent.parent;
    }
    return MatrixUtils.transformRect(transform, node.rect);
  }

  static int _depth(SemanticsNode node) {
    var depth = 0;
    var parent = node.parent;
    while (parent != null) {
      depth += 1;
      parent = parent.parent;
    }
    return depth;
  }

  static String _clean(String value) => value.replaceAll('\n', ' ').trim();

  static List<String> _actionsOf(SemanticsData data) {
    const actions = <SemanticsAction>[
      SemanticsAction.tap,
      SemanticsAction.longPress,
      SemanticsAction.scrollUp,
      SemanticsAction.scrollDown,
      SemanticsAction.scrollLeft,
      SemanticsAction.scrollRight,
      SemanticsAction.setText,
      SemanticsAction.paste,
      SemanticsAction.copy,
      SemanticsAction.cut,
      SemanticsAction.dismiss,
      SemanticsAction.increase,
      SemanticsAction.decrease,
      SemanticsAction.showOnScreen,
    ];
    return [
      for (final action in actions)
        if (data.hasAction(action)) action.name,
    ];
  }

  static List<String> _flagsOf(SemanticsData data) {
    const flags = <SemanticsFlag>[
      SemanticsFlag.isButton,
      SemanticsFlag.isTextField,
      SemanticsFlag.isFocused,
      SemanticsFlag.isEnabled,
      SemanticsFlag.isSelected,
      SemanticsFlag.isHidden,
      SemanticsFlag.isReadOnly,
      SemanticsFlag.isMultiline,
      SemanticsFlag.isLink,
      SemanticsFlag.isImage,
      SemanticsFlag.isHeader,
    ];
    return [
      for (final flag in flags)
        if (data.hasFlag(flag)) flag.name,
    ];
  }

  static String get _route => McpRouteTracker.current;

  static double _round(double v) => (v * 10).round() / 10;
}

class _UiNode {
  const _UiNode({
    required this.snapshotId,
    required this.semanticsId,
    required this.label,
    required this.value,
    required this.hint,
    required this.tooltip,
    required this.rect,
    required this.actions,
    required this.flags,
    required this.depth,
  });

  final int snapshotId;
  final int semanticsId;
  final String label;
  final String value;
  final String hint;
  final String tooltip;
  final Rect rect;
  final List<String> actions;
  final List<String> flags;
  final int depth;

  String get role {
    if (flags.contains('textField')) return 'textField';
    if (flags.contains('button')) return 'button';
    if (actions.contains('tap')) return 'clickable';
    return 'text';
  }
}

class _FocusedField {
  const _FocusedField(this.node);
  final SemanticsNode node;
}
