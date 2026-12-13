import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/topic_card_style.dart';
import '../../navigation/nav_action_bus.dart';
import '../../pages/search_page.dart';
import '../../pages/settings_page.dart';
import '../../pages/topic_detail_page/topic_detail_page.dart';
import '../../providers/apk_update_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/toast_service.dart';
import '../../services/update_service.dart';
import '../../theme/mojian_theme.dart';
import 'mcp_hot_update.dart';
import 'mcp_route_tracker.dart';
import 'mcp_server.dart';
import 'mcp_types.dart';
import 'mcp_ui_bridge.dart';

/// CFluxDo 的 MCP 工具集合。
///
/// 设计目标：让 AI 不只知道“应用开着”，而是能观察界面、操作界面、改设置、
/// 统一字号、热更新配置，并在需要时走 APK OTA。所有工具返回 JSON。
class McpTools {
  McpTools({
    required this.container,
    required this.navigatorKey,
  }) : hotUpdate = McpHotUpdateService(
         container: container,
         navigatorKey: navigatorKey,
       );

  static const String repo = 'u-9v/CFluxDo';
  static const String ciReleaseTag = 'ci-latest';

  final ProviderContainer container;
  final GlobalKey<NavigatorState> navigatorKey;
  final McpHotUpdateService hotUpdate;

  SharedPreferences get prefs => container.read(sharedPreferencesProvider);
  AppPreferences get preferences => container.read(preferencesProvider);
  ThemeState get themeState => container.read(themeProvider);

  late final List<McpTool> all = <McpTool>[
    _tool(
      'cfluxdo_status',
      '查看 CFluxDo 当前状态：版本、路由、底部 tab、主题、字号、MCP 服务与热更新状态。',
      _object({}),
      (args) => _status(),
    ),
    _tool(
      'cfluxdo_ui_snapshot',
      '读取当前界面的语义树。返回带 node_id、文本、角色、bounds、可执行动作的节点列表；'
          'node_id 供 cfluxdo_ui_tap / cfluxdo_ui_input 使用。',
      _object({
        'include_screenshot': _boolean('同时附带 PNG 截图 base64（较大）'),
        'max_nodes': _integer('最多返回节点数，1~400，默认 160'),
      }),
      (args) => _snapshot(args),
    ),
    _tool(
      'cfluxdo_ui_screenshot',
      '截取 CFluxDo 当前界面 PNG，返回 base64（不含系统状态栏）。',
      _object({'pixel_ratio': _number('0.2~1.0，默认 0.75')}),
      (args) => _screenshot(args),
    ),
    _tool(
      'cfluxdo_ui_tap',
      '点击界面元素。优先传 node_id（来自最近一次 snapshot），也可传 text 模糊匹配，'
          '或直接传 x/y 坐标。long_press=true 时长按。',
      _object({
        'node_id': _integer('快照里的 node_id'),
        'text': _string('按可见文本匹配（精确优先，其次包含）'),
        'x': _number('屏幕逻辑坐标 x'),
        'y': _number('屏幕逻辑坐标 y'),
        'long_press': _boolean('是否长按'),
      }),
      (args) => _tap(args),
    ),
    _tool(
      'cfluxdo_ui_swipe',
      '从起点滑到终点；用于翻页、下拉刷新、打开侧栏等。',
      _object({
        'start_x': _number('起点 x'),
        'start_y': _number('起点 y'),
        'end_x': _number('终点 x'),
        'end_y': _number('终点 y'),
        'duration_ms': _integer('滑动时长，默认 300ms'),
      }, requiredKeys: ['start_x', 'start_y', 'end_x', 'end_y']),
      (args) => _swipe(args),
    ),
    _tool(
      'cfluxdo_ui_scroll',
      '在指定位置上下滚动列表。delta_y 为正表示向上滚（内容上移）。',
      _object({
        'x': _number('滚动中心 x'),
        'y': _number('滚动中心 y'),
        'delta_y': _number('滚动距离，正数向上，负数向下'),
      }, requiredKeys: ['x', 'y', 'delta_y']),
      (args) => _scroll(args),
    ),
    _tool(
      'cfluxdo_ui_input',
      '向当前聚焦的输入框写入文字（不唤起系统输入法）。可先传 node_id/text_match '
          '定位并点击输入框。写入后需自行点击发送/搜索按钮。',
      _object({
        'text': _string('要写入的文字'),
        'node_id': _integer('输入框 node_id（可选）'),
        'text_match': _string('按输入框可见文本定位（可选）'),
      }, requiredKeys: ['text']),
      (args) => _input(args),
    ),
    _tool(
      'cfluxdo_ui_back',
      '执行系统返回（关闭当前页面/弹层）。',
      _object({}),
      (args) => McpUiBridge.back(),
    ),
    _tool(
      'cfluxdo_navigate',
      '切换底部 tab 或打开页面。destination 支持：home/profile/notifications/messages/'
          'chat/bookmarks/history/drafts/seeking/browser/settings/search/topic。'
          'search 需 query；topic 需 topic_id。',
      _object({
        'destination': _string('目标入口'),
        'query': _string('搜索词（destination=search）'),
        'topic_id': _integer('话题 id（destination=topic）'),
        'post_number': _integer('跳到指定楼层（可选）'),
      }, requiredKeys: ['destination']),
      (args) => _navigate(args),
    ),
    _tool(
      'cfluxdo_settings_list',
      '列出 MCP 可读写的常用设置及当前值。',
      _object({}),
      (args) => _settingsList(),
    ),
    _tool(
      'cfluxdo_settings_get',
      '读取单个设置项。',
      _object({'key': _string('设置 key')}, requiredKeys: ['key']),
      (args) => _settingsGet(args),
    ),
    _tool(
      'cfluxdo_settings_set',
      '写入单个设置项并立即生效。key 见 cfluxdo_settings_list。',
      _object({
        'key': _string('设置 key'),
        'value': {'description': '新值；类型随 key 变化，null 表示清除'},
      }, requiredKeys: ['key', 'value']),
      (args) => _settingsSet(args),
    ),
    _tool(
      'cfluxdo_font_get',
      '读取首页话题卡标题字号、帖子正文实际字号、正文缩放与是否统一。',
      _object({}),
      (args) async => {'ok': true, ...hotUpdate.effectiveFontState()},
    ),
    _tool(
      'cfluxdo_font_set',
      '分别设置字号。target=home 改首页标题；post 改正文缩放；both 直接把两处'
          '统一到 sp；unified 同 both。统一字号范围 10~32。',
      _object({
        'target': _string('home/post/both/unified'),
        'sp': _number('目标字号 sp'),
        'scale': _number('正文缩放 0.8~1.4（target=post 时可用）'),
      }, requiredKeys: ['target']),
      (args) => _fontSet(args),
    ),
    _tool(
      'cfluxdo_font_unify',
      '让首页话题卡标题与帖子正文严格使用同一字号（推荐后续操作用这个）。',
      _object({'sp': _number('统一字号 10~32')}, requiredKeys: ['sp']),
      (args) => _fontUnify(args),
    ),
    _tool(
      'cfluxdo_hot_update_apply',
      '通过 MCP 热更新界面配置，立即生效并持久化。patch 支持 fonts/theme/topicCard/flags。',
      _object({
        'patch': {
          'type': 'object',
          'description':
              '补丁对象，例如 {"version":"1","fonts":{"unifiedSp":16},'
              '"theme":{"mode":"dark"},"flags":{"homeRefreshButton":true}}',
        },
        'persist': _boolean('是否持久化，默认 true'),
      }, requiredKeys: ['patch']),
      (args) => _hotUpdateApply(args),
    ),
    _tool(
      'cfluxdo_hot_update_status',
      '查看当前热更新包、应用时间、版本与实际字号。',
      _object({}),
      (args) async => hotUpdate.status(),
    ),
    _tool(
      'cfluxdo_hot_update_revert',
      '回滚最近一次热更新，恢复热更新前的设置快照。',
      _object({}),
      (args) => hotUpdate.revert(),
    ),
    _tool(
      'cfluxdo_hot_update_load',
      '从 URL 下载 JSON 热更新包并应用。',
      _object({
        'url': _string('http(s) JSON 地址'),
        'persist': _boolean('是否持久化，默认 true'),
      }, requiredKeys: ['url']),
      (args) => _hotUpdateLoad(args),
    ),
    _tool(
      'cfluxdo_update_check',
      '检查 GitHub Actions 的 ci-latest Release，返回可下载的 APK。',
      _object({}),
      (args) => _updateCheck(),
    ),
    _tool(
      'cfluxdo_update_install',
      '下载 ci-latest Release 的 APK 并拉起系统安装器（需要用户在手机上确认）。',
      _object({'asset_name': _string('指定 APK 文件名（可选）')}),
      (args) => _updateInstall(args),
    ),
    _tool(
      'cfluxdo_update_status',
      '查看 APK 下载/安装进度。',
      _object({}),
      (args) async {
        final state = container.read(apkUpdateProvider);
        return {
          'ok': true,
          'status': state.status.name,
          'progress': state.progress,
          'asset': state.asset?.name,
          'error': state.error,
        };
      },
    ),
    _tool(
      'cfluxdo_toast',
      '在手机上弹一条 Toast，用于向机主反馈 AI 的操作结果。',
      _object({
        'message': _string('提示文字'),
        'type': _string('info/success/error'),
      }, requiredKeys: ['message']),
      (args) => _toast(args),
    ),
  ];

  McpTool _tool(
    String name,
    String description,
    Map<String, Object?> inputSchema,
    Future<Object?> Function(Map<String, dynamic> args) handler,
  ) => McpTool(
    name: name,
    description: description,
    inputSchema: inputSchema,
    handler: handler,
  );

  McpTool? find(String name) {
    for (final tool in all) {
      if (tool.name == name) return tool;
    }
    return null;
  }

  Future<Map<String, Object?>> _status() async {
    final info = await PackageInfo.fromPlatform();
    final serverStatus = McpServerRuntime.instance.status.value;
    return {
      'ok': true,
      'app': {
        'name': info.appName,
        'package': info.packageName,
        'version': info.version,
        'build': info.buildNumber,
      },
      'route': McpRouteTracker.current,
      'route_stack': McpRouteTracker.stack,
      'tab': McpAppState.currentTab,
      'theme': {
        'ui_style': themeState.uiStyle.name,
        'mode': themeState.mode.name,
        'font_family': themeState.fontFamily.name,
      },
      'font': hotUpdate.effectiveFontState(),
      'mcp': serverStatus.toJson(),
      'hot_update': hotUpdate.status(),
      'screen': _screenSize(),
      'capabilities': {
        'ui_automation': true,
        'screenshot': true,
        'settings': true,
        'font_unify': true,
        'hot_update': true,
        'apk_ota': true,
      },
    };
  }

  Future<Map<String, Object?>> _snapshot(Map<String, dynamic> args) async {
    final includeScreenshot = args['include_screenshot'] == true;
    final maxNodes = _intOf(args['max_nodes'], 160);
    final result = McpUiBridge.snapshot(maxNodes: maxNodes);
    if (includeScreenshot) {
      result['screenshot'] = await McpUiBridge.screenshot();
    }
    return result;
  }

  Future<Map<String, Object?>> _screenshot(Map<String, dynamic> args) =>
      McpUiBridge.screenshot(pixelRatio: _doubleOf(args['pixel_ratio'], 0.75));

  Future<Map<String, Object?>> _tap(Map<String, dynamic> args) async {
    final nodeId = args['node_id'];
    final text = args['text']?.toString();
    final x = _doubleOrNull(args['x']);
    final y = _doubleOrNull(args['y']);
    if (nodeId == null && (text == null || text.isEmpty) && (x == null || y == null)) {
      throw McpToolException('需要 node_id、text 或 x/y 之一');
    }
    return McpUiBridge.tap(
      nodeId: nodeId is num ? nodeId.toInt() : null,
      text: text,
      x: x,
      y: y,
      longPress: args['long_press'] == true,
    );
  }

  Future<Map<String, Object?>> _swipe(Map<String, dynamic> args) {
    return McpUiBridge.swipe(
      startX: _doubleOf(args['start_x'], 0),
      startY: _doubleOf(args['start_y'], 0),
      endX: _doubleOf(args['end_x'], 0),
      endY: _doubleOf(args['end_y'], 0),
      durationMs: _intOf(args['duration_ms'], 300),
    );
  }

  Future<Map<String, Object?>> _scroll(Map<String, dynamic> args) {
    return McpUiBridge.scroll(
      x: _doubleOf(args['x'], 0),
      y: _doubleOf(args['y'], 0),
      deltaY: _doubleOf(args['delta_y'], 0),
    );
  }

  Future<Map<String, Object?>> _input(Map<String, dynamic> args) {
    final nodeId = args['node_id'];
    return McpUiBridge.inputText(
      text: args['text']?.toString() ?? '',
      nodeId: nodeId is num ? nodeId.toInt() : null,
      textMatch: args['text_match']?.toString(),
    );
  }

  Future<Map<String, Object?>> _navigate(Map<String, dynamic> args) async {
    final destination = args['destination']?.toString() ?? '';
    const tabs = {
      NavEntryIds.home,
      NavEntryIds.profile,
      NavEntryIds.notifications,
      NavEntryIds.messages,
      NavEntryIds.chat,
      NavEntryIds.bookmarks,
      NavEntryIds.history,
      NavEntryIds.drafts,
      NavEntryIds.seeking,
      NavEntryIds.browser,
    };
    final nav = navigatorKey.currentState;
    final context = navigatorKey.currentContext;
    if (destination == 'settings') {
      if (nav == null) throw McpToolException('Navigator 尚未就绪');
      // Navigator.push 的 Future 在路由被 pop 时才完成；这里不能 await，
      // 否则 MCP 调用会一直挂到用户离开页面。
      unawaited(
        nav.push(
          MaterialPageRoute(
            settings: const RouteSettings(name: 'settings'),
            builder: (_) => const SettingsPage(),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      return {'ok': true, 'destination': destination, 'route': McpRouteTracker.current};
    }
    if (destination == 'search') {
      if (nav == null) throw McpToolException('Navigator 尚未就绪');
      final query = args['query']?.toString();
      unawaited(
        nav.push(
          MaterialPageRoute(
            settings: const RouteSettings(name: 'search'),
            builder: (_) => SearchPage(initialQuery: query),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      return {'ok': true, 'destination': destination, 'route': McpRouteTracker.current};
    }
    if (destination == 'topic') {
      if (nav == null) throw McpToolException('Navigator 尚未就绪');
      final topicId = _intOf(args['topic_id'], 0);
      if (topicId <= 0) throw McpToolException('destination=topic 需要正整数 topic_id');
      unawaited(
        nav.push(
          MaterialPageRoute(
            settings: RouteSettings(name: 'topic/$topicId'),
            builder: (_) => TopicDetailPage(
              topicId: topicId,
              scrollToPostNumber: _intOrNull(args['post_number']),
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      return {
        'ok': true,
        'destination': destination,
        'topic_id': topicId,
        'route': McpRouteTracker.current,
      };
    }
    if (!tabs.contains(destination)) {
      throw McpToolException('不支持的 destination: $destination');
    }
    // 从详情/设置页切 tab 时先回到根路由，避免页面盖住目标 tab。
    nav?.popUntil((route) => route.isFirst);
    container.read(navDestinationRequestProvider.notifier).state =
        NavDestinationRequest(
          targetId: destination,
          nonce: DateTime.now().microsecondsSinceEpoch,
        );
    await Future<void>.delayed(const Duration(milliseconds: 260));
    return {
      'ok': true,
      'destination': destination,
      'tab': McpAppState.currentTab,
      'route': McpRouteTracker.current,
      'has_context': context != null,
    };
  }

  Future<Map<String, Object?>> _settingsList() async {
    final p = preferences;
    final t = themeState;
    final settings = <Map<String, Object?>>[
      _s('reading.unifiedSp', p.unifiedReadingFontSize, 'number'),
      _s('reading.homeTitleSp', p.topicCardStyle.titleFontSize, 'number'),
      _s('reading.contentFontScale', p.contentFontScale, 'number'),
      _s('reading.autoPanguSpacing', p.autoPanguSpacing, 'boolean'),
      _s('reading.displayPanguSpacing', p.displayPanguSpacing, 'boolean'),
      _s('reading.longPressPreview', p.longPressPreview, 'boolean'),
      _s('reading.showSignatures', p.showSignatures, 'boolean'),
      _s('reading.showTopicCreationTime', p.showTopicCreationTime, 'boolean'),
      _s('reading.defaultExpandReplies', p.defaultExpandReplies, 'boolean'),
      _s('home.refreshButton', p.homeRefreshButton, 'boolean'),
      _s('home.fabRefreshOnScrollUp', p.homeFabRefreshOnScrollUp, 'boolean'),
      _s('home.anonymousShare', p.anonymousShare, 'boolean'),
      _s('home.portraitLock', p.portraitLock, 'boolean'),
      _s('home.fullscreenSwipeBack', p.fullscreenSwipeBack, 'boolean'),
      _s('theme.mode', t.mode.name, 'string'),
      _s('theme.uiStyle', t.uiStyle.name, 'string'),
      _s('theme.fontFamily', t.fontFamily.name, 'string'),
      _s('theme.serifTitles', t.mojianSerifTitles, 'boolean'),
      _s('topicCard.showAuthor', p.topicCardStyle.showAuthor, 'boolean'),
      _s('topicCard.showTags', p.topicCardStyle.showTags, 'boolean'),
      _s('topicCard.showReplies', p.topicCardStyle.showReplies, 'boolean'),
      _s('topicCard.showExcerpt', p.topicCardStyle.showExcerpt, 'boolean'),
      _s('topicCard.showImages', p.topicCardStyle.showImages, 'boolean'),
      _s('topicCard.maxCollapsedLines', p.topicCardStyle.maxCollapsedLines, 'number'),
      _s('topicCard.avatarLayout', p.topicCardStyle.avatarLayout.name, 'string'),
      _s('mcp.enabled', prefs.getBool(McpServerRuntime.enabledKey) ?? true, 'boolean'),
      _s('mcp.port', prefs.getInt(McpServerRuntime.portKey) ?? McpServerRuntime.defaultPort, 'number'),
    ];
    return {'ok': true, 'settings': settings};
  }

  Future<Map<String, Object?>> _settingsGet(Map<String, dynamic> args) async {
    final key = args['key']?.toString() ?? '';
    final list = await _settingsList();
    final settings = list['settings'] as List<Map<String, Object?>>;
    for (final item in settings) {
      if (item['key'] == key) return {'ok': true, 'setting': item};
    }
    throw McpToolException('未知设置 key: $key');
  }

  Future<Map<String, Object?>> _settingsSet(Map<String, dynamic> args) async {
    final key = args['key']?.toString() ?? '';
    final value = args['value'];
    final notifier = container.read(preferencesProvider.notifier);
    final themeNotifier = container.read(themeProvider.notifier);
    switch (key) {
      case 'reading.unifiedSp':
        await notifier.setUnifiedReadingFontSize(_doubleOrNull(value));
        break;
      case 'reading.homeTitleSp':
        final sp = _doubleOf(value, preferences.topicCardStyle.titleFontSize);
        await notifier.setTopicCardStyle(
          preferences.topicCardStyle.copyWith(
            titleFontSize: sp.clamp(13.0, 18.0),
          ),
        );
        break;
      case 'reading.contentFontScale':
        await notifier.setContentFontScale(_doubleOf(value, 1));
        break;
      case 'reading.autoPanguSpacing':
        await notifier.setAutoPanguSpacing(value == true);
        break;
      case 'reading.displayPanguSpacing':
        await notifier.setDisplayPanguSpacing(value == true);
        break;
      case 'reading.longPressPreview':
        await notifier.setLongPressPreview(value == true);
        break;
      case 'reading.showSignatures':
        await notifier.setShowSignatures(value == true);
        break;
      case 'reading.showTopicCreationTime':
        await notifier.setShowTopicCreationTime(value == true);
        break;
      case 'reading.defaultExpandReplies':
        await notifier.setDefaultExpandReplies(value == true);
        break;
      case 'home.refreshButton':
        await notifier.setHomeRefreshButton(value == true);
        break;
      case 'home.fabRefreshOnScrollUp':
        await notifier.setHomeFabRefreshOnScrollUp(value == true);
        break;
      case 'home.anonymousShare':
        await notifier.setAnonymousShare(value == true);
        break;
      case 'home.portraitLock':
        await notifier.setPortraitLock(value == true);
        break;
      case 'home.fullscreenSwipeBack':
        await notifier.setFullscreenSwipeBack(value == true);
        break;
      case 'theme.mode':
        final mode = _parseThemeMode(value?.toString());
        if (mode == null) throw McpToolException('theme.mode 只支持 system/light/dark');
        await themeNotifier.setThemeMode(mode);
        break;
      case 'theme.uiStyle':
        final style = _parseUiStyle(value?.toString());
        if (style == null) {
          throw McpToolException('theme.uiStyle 只支持 mojian/classic/claude/vscode');
        }
        await themeNotifier.setUiStyle(style);
        break;
      case 'theme.fontFamily':
        final family = value?.toString() == 'miSans'
            ? AppFontFamily.miSans
            : AppFontFamily.system;
        await themeNotifier.setFontFamily(family);
        break;
      case 'theme.serifTitles':
        await themeNotifier.setMojianSerifTitles(value == true);
        break;
      case 'topicCard.showAuthor':
        await _setCard((s) => s.copyWith(showAuthor: value == true));
        break;
      case 'topicCard.showTags':
        await _setCard((s) => s.copyWith(showTags: value == true));
        break;
      case 'topicCard.showReplies':
        await _setCard((s) => s.copyWith(showReplies: value == true));
        break;
      case 'topicCard.showExcerpt':
        await _setCard((s) => s.copyWith(showExcerpt: value == true));
        break;
      case 'topicCard.showImages':
        await _setCard((s) => s.copyWith(showImages: value == true));
        break;
      case 'topicCard.maxCollapsedLines':
        final lines = _intOf(value, 3).clamp(1, 3);
        await _setCard((s) => s.copyWith(maxCollapsedLines: lines));
        break;
      case 'topicCard.avatarLayout':
        final layout = value?.toString() == 'column'
            ? TopicCardAvatarLayout.column
            : TopicCardAvatarLayout.inline;
        await _setCard((s) => s.copyWith(avatarLayout: layout));
        break;
      case 'mcp.enabled':
        await prefs.setBool(McpServerRuntime.enabledKey, value == true);
        _scheduleMcpRestart();
        break;
      case 'mcp.port':
        await prefs.setInt(
          McpServerRuntime.portKey,
          _intOf(value, McpServerRuntime.defaultPort).clamp(1024, 65535),
        );
        _scheduleMcpRestart();

        break;
      default:
        throw McpToolException('未知或不支持写入的设置 key: $key');
    }
    return {
      'ok': true,
      'key': key,
      'value': value,
      'font': hotUpdate.effectiveFontState(),
    };
  }

  Future<void> _setCard(TopicCardStyle Function(TopicCardStyle) update) async {
    await container
        .read(preferencesProvider.notifier)
        .setTopicCardStyle(update(preferences.topicCardStyle));
  }

  void _scheduleMcpRestart() {
    Future<void>.delayed(const Duration(milliseconds: 450), () async {
      try {
        await McpServerRuntime.instance.configure(
          container: container,
          navigatorKey: navigatorKey,
        );
      } catch (_) {
        // 服务重启失败会在 status 里体现。
      }
    });
  }

  Future<Map<String, Object?>> _fontSet(Map<String, dynamic> args) async {
    final target = args['target']?.toString() ?? '';
    final sp = _doubleOrNull(args['sp']);
    final scale = _doubleOrNull(args['scale']);
    final notifier = container.read(preferencesProvider.notifier);
    if (target == 'unified' || target == 'both') {
      if (sp == null) throw McpToolException('target=$target 需要 sp');
      await notifier.setUnifiedReadingFontSize(sp);
    } else if (target == 'home') {
      if (sp == null) throw McpToolException('target=home 需要 sp');
      await notifier.setTopicCardStyle(
        preferences.topicCardStyle.copyWith(
          titleFontSize: sp.clamp(13.0, 18.0),
        ),
      );
    } else if (target == 'post') {
      if (scale != null) {
        await notifier.setContentFontScale(scale);
      } else if (sp != null) {
        final base = (hotUpdate.effectiveFontState()['post_base_sp'] as num)
            .toDouble();
        await notifier.setContentFontScale(base <= 0 ? 1 : sp / base);
      } else {
        throw McpToolException('target=post 需要 sp 或 scale');
      }
    } else {
      throw McpToolException('target 只支持 home/post/both/unified');
    }
    return {'ok': true, 'font': hotUpdate.effectiveFontState()};
  }

  Future<Map<String, Object?>> _fontUnify(Map<String, dynamic> args) async {
    final sp = _doubleOrNull(args['sp']);
    if (sp == null) throw McpToolException('需要 sp');
    await container
        .read(preferencesProvider.notifier)
        .setUnifiedReadingFontSize(sp);
    final state = hotUpdate.effectiveFontState();
    return {
      'ok': state['equal'] == true,
      'font': state,
      'message': state['equal'] == true
          ? '首页标题与帖子正文已统一为 ${state['home_title_sp']}sp'
          : '字号未完全一致，请检查范围（10~32sp）',
    };
  }

  Future<Map<String, Object?>> _hotUpdateApply(
    Map<String, dynamic> args,
  ) async {
    final raw = args['patch'];
    if (raw is! Map) throw McpToolException('patch 必须是 JSON 对象');
    final patch = raw.map((key, value) => MapEntry(key.toString(), value));
    return hotUpdate.apply(patch, persist: args['persist'] != false);
  }

  Future<Map<String, Object?>> _hotUpdateLoad(
    Map<String, dynamic> args,
  ) async {
    final url = args['url']?.toString() ?? '';
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw McpToolException('url 必须是 http(s) 地址');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'CFluxDo-MCP');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw McpToolException('下载失败：HTTP ${response.statusCode}');
      }
      final raw = await utf8.decoder.bind(response).join();
      if (raw.length > 1024 * 1024) {
        throw McpToolException('热更新包超过 1MB，已拒绝');
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw McpToolException('热更新包不是 JSON 对象');
      final patch = decoded.map((key, value) => MapEntry(key.toString(), value));
      final result = await hotUpdate.apply(
        patch,
        persist: args['persist'] != false,
      );
      result['source'] = url;
      return result;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> _updateCheck() async {
    final info = await PackageInfo.fromPlatform();
    final release = await _fetchCiRelease();
    final assets = _apkAssets(release);
    return {
      'ok': true,
      'repository': repo,
      'current_version': '${info.version}+${info.buildNumber}',
      'tag': release['tag_name'],
      'name': release['name'],
      'published_at': release['published_at'],
      'body': release['body'],
      'assets': [
        for (final asset in assets)
          {
            'name': asset.name,
            'architecture': asset.architecture,
            'size': asset.size,
            'download_url': asset.downloadUrl,
          },
      ],
      'install_supported': Platform.isAndroid,
    };
  }

  Future<Map<String, Object?>> _updateInstall(Map<String, dynamic> args) async {
    if (!Platform.isAndroid) throw McpToolException('当前平台不支持 APK 安装');
    final release = await _fetchCiRelease();
    final assets = _apkAssets(release);
    if (assets.isEmpty) throw McpToolException('ci-latest 没有 APK 资产');
    final requested = args['asset_name']?.toString();
    ApkAsset? chosen;
    if (requested != null && requested.isNotEmpty) {
      for (final asset in assets) {
        if (asset.name == requested) {
          chosen = asset;
          break;
        }
      }
      if (chosen == null) throw McpToolException('找不到 APK: $requested');
    } else {
      final abis = (await DeviceInfoPlugin().androidInfo).supportedAbis;
      chosen = UpdateService.pickApkAsset(abis, assets) ?? assets.first;
    }
    await container.read(apkUpdateProvider.notifier).start(chosen);
    return {
      'ok': true,
      'started': true,
      'asset': chosen.name,
      'download_url': chosen.downloadUrl,
      'note': '下载完成后会拉起系统安装器，需要机主在手机上点“安装”。',
    };
  }

  Future<Map<String, dynamic>> _fetchCiRelease() async {
    final uri = Uri.parse(
      'https://api.github.com/repos/$repo/releases/tags/$ciReleaseTag',
    );
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      request.headers
        ..set(HttpHeaders.userAgentHeader, 'CFluxDo-MCP')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final response = await request.close();
      final raw = await utf8.decoder.bind(response).join();
      if (response.statusCode != HttpStatus.ok) {
        throw McpToolException(
          '获取 $ciReleaseTag 失败：HTTP ${response.statusCode} $raw',
        );
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw McpToolException('GitHub Release 响应格式异常');
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }

  List<ApkAsset> _apkAssets(Map<String, dynamic> release) {
    final rawAssets = release['assets'];
    if (rawAssets is! List) return const [];
    final assets = <ApkAsset>[];
    for (final raw in rawAssets) {
      if (raw is! Map) continue;
      final name = raw['name']?.toString() ?? '';
      final url = raw['browser_download_url']?.toString() ?? '';
      if (!name.toLowerCase().endsWith('.apk') || url.isEmpty) continue;
      assets.add(
        ApkAsset(
          downloadUrl: url,
          architecture: UpdateService.abiOfFileName(name) ?? 'universal',
          size: _intOf(raw['size'], 0),
          name: name,
        ),
      );
    }
    return assets;
  }

  Future<Map<String, Object?>> _toast(Map<String, dynamic> args) async {
    final message = args['message']?.toString() ?? '';
    if (message.isEmpty) throw McpToolException('message 不能为空');
    switch (args['type']?.toString()) {
      case 'success':
        ToastService.showSuccess(message);
      case 'error':
        ToastService.showError(message);
      default:
        ToastService.showInfo(message);
    }
    return {'ok': true, 'message': message};
  }

  Map<String, Object?> _screenSize() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return const {};
    final view = views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    return {'width': size.width, 'height': size.height};
  }

  static Map<String, Object?> _s(
    String key,
    Object? value,
    String type,
  ) => {'key': key, 'value': value, 'type': type};

  static int _intOf(Object? value, int fallback) {
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? fallback;
  }

  static int? _intOrNull(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  static double _doubleOf(Object? value, double fallback) =>
      _doubleOrNull(value) ?? fallback;

  static double? _doubleOrNull(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('$value');
  }

  static ThemeMode? _parseThemeMode(String? value) => switch (value) {
    'system' => ThemeMode.system,
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => null,
  };

  static UiStyle? _parseUiStyle(String? value) => switch (value) {
    'mojian' => UiStyle.mojian,
    'classic' => UiStyle.classic,
    'claude' => UiStyle.claude,
    'vscode' => UiStyle.vscode,
    _ => null,
  };

  static Map<String, Object?> _object(
    Map<String, Object?> properties, {
    List<String> requiredKeys = const [],
  }) => {
    'type': 'object',
    'properties': properties,
    if (requiredKeys.isNotEmpty) 'required': requiredKeys,
    'additionalProperties': false,
  };

  static Map<String, Object?> _string(String description) => {
    'type': 'string',
    'description': description,
  };

  static Map<String, Object?> _number(String description) => {
    'type': 'number',
    'description': description,
  };

  static Map<String, Object?> _integer(String description) => {
    'type': 'integer',
    'description': description,
  };

  static Map<String, Object?> _boolean(String description) => {
    'type': 'boolean',
    'description': description,
  };
}
