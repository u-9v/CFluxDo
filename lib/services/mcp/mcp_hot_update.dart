import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/topic_card_style.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';
import '../../theme/mojian_theme.dart';

/// MCP 热更新：把一份 JSON 补丁即时应用到运行中的界面，并持久化到本地。
///
/// 支持的范围：
/// - `fonts`: 统一字号 / 首页标题字号 / 正文缩放
/// - `theme`: 明暗模式、界面风格、字体族、墨笺宋体标题
/// - `topicCard`: 首页话题卡样式（标题字号、摘要、头像布局等）
/// - `flags`: 常用功能开关
///
/// 这是“不重新安装 APK 就能改 UI/配置”的热更新；Dart 代码本身仍走
/// `app.update` 的 APK 升级通道。
class McpHotUpdateService {
  McpHotUpdateService({
    required this.container,
    required this.navigatorKey,
  });

  static const String bundleKey = 'mcp_hot_update_bundle';
  static const String appliedAtKey = 'mcp_hot_update_applied_at';
  static const String previousKey = 'mcp_hot_update_previous';
  static const String lastVersionKey = 'mcp_hot_update_version';

  final ProviderContainer container;
  final GlobalKey<NavigatorState> navigatorKey;

  SharedPreferences get _prefs => container.read(sharedPreferencesProvider);
  AppPreferences get _prefsState => container.read(preferencesProvider);
  ThemeState get _themeState => container.read(themeProvider);

  Future<Map<String, Object?>> apply(
    Map<String, dynamic> bundle, {
    bool persist = true,
  }) async {
    final changes = <String>[];
    final warnings = <String>[];
    final errors = <String>[];

    if (persist) {
      await _savePreviousSnapshotOnce();
    }

    final card = _asMap(bundle['topicCard']);
    if (card != null) {
      await _applyTopicCard(card, changes, warnings, errors);
    }

    final fonts = _asMap(bundle['fonts']);
    if (fonts != null) {
      await _applyFonts(fonts, changes, errors);
    }

    final theme = _asMap(bundle['theme']);
    if (theme != null) {
      await _applyTheme(theme, changes, errors);
    }

    final flags = _asMap(bundle['flags']);
    if (flags != null) {
      await _applyFlags(flags, changes, errors);
    }

    final version = (bundle['version'] ?? '').toString();
    final note = (bundle['note'] ?? '').toString();
    if (persist) {
      final now = DateTime.now().toIso8601String();
      await _prefs.setString(bundleKey, jsonEncode(bundle));
      await _prefs.setString(appliedAtKey, now);
      if (version.isNotEmpty) {
        await _prefs.setString(lastVersionKey, version);
      }
    }

    return {
      'ok': errors.isEmpty,
      'applied': errors.isEmpty,
      'version': version.isEmpty ? null : version,
      'note': note.isEmpty ? null : note,
      'changes': changes,
      'warnings': warnings,
      'errors': errors,
      'font': effectiveFontState(),
      'persisted': persist,
    };
  }

  Future<Map<String, Object?>> applyPersisted() async {
    final raw = _prefs.getString(bundleKey);
    if (raw == null || raw.isEmpty) {
      return {'ok': true, 'applied': false, 'reason': '没有持久化的热更新'};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return {'ok': false, 'applied': false, 'error': '热更新包不是 JSON 对象'};
      }
      return await apply(
        decoded.map((key, value) => MapEntry(key.toString(), value)),
        persist: false,
      );
    } catch (error) {
      return {'ok': false, 'applied': false, 'error': '$error'};
    }
  }

  Map<String, Object?> status() {
    final raw = _prefs.getString(bundleKey);
    Object? parsed;
    if (raw != null && raw.isNotEmpty) {
      try {
        parsed = jsonDecode(raw);
      } catch (_) {
        parsed = raw;
      }
    }
    return {
      'ok': true,
      'has_bundle': raw != null && raw.isNotEmpty,
      'bundle': parsed,
      'applied_at': _prefs.getString(appliedAtKey),
      'version': _prefs.getString(lastVersionKey),
      'font': effectiveFontState(),
    };
  }

  Future<Map<String, Object?>> revert() async {
    final raw = _prefs.getString(previousKey);
    if (raw == null || raw.isEmpty) {
      await _prefs.remove(bundleKey);
      await _prefs.remove(appliedAtKey);
      await _prefs.remove(lastVersionKey);
      return {
        'ok': true,
        'reverted': false,
        'reason': '没有热更新前快照；已清除热更新包',
        'font': effectiveFontState(),
      };
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return {'ok': false, 'error': '快照不是 JSON 对象'};
      }
      final snapshot = decoded.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      final changes = <String>[];
      final errors = <String>[];

      final prevCard = snapshot['topicCard']?.toString();
      if (prevCard != null) {
        await container
            .read(preferencesProvider.notifier)
            .setTopicCardStyle(TopicCardStyle.fromJsonString(prevCard));
        changes.add('topicCard');
      }
      final prevScale = _asDouble(snapshot['contentFontScale']);
      if (prevScale != null) {
        await container
            .read(preferencesProvider.notifier)
            .setContentFontScale(prevScale);
        changes.add('contentFontScale');
      }
      final prevUnified = _asDouble(snapshot['unifiedReadingFontSize']);
      await container
          .read(preferencesProvider.notifier)
          .setUnifiedReadingFontSize(prevUnified);
      changes.add('unifiedReadingFontSize');

      final prevMode = snapshot['themeMode']?.toString();
      if (prevMode != null) {
        final mode = _parseThemeMode(prevMode);
        if (mode != null) {
          await container.read(themeProvider.notifier).setThemeMode(mode);
          changes.add('themeMode');
        }
      }
      final prevStyle = snapshot['uiStyle']?.toString();
      if (prevStyle != null) {
        final style = _parseUiStyle(prevStyle);
        if (style != null) {
          await container.read(themeProvider.notifier).setUiStyle(style);
          changes.add('uiStyle');
        }
      }

      final prevFlags = _asMap(snapshot['flags']);
      if (prevFlags != null) {
        await _applyFlags(prevFlags, changes, errors);
      }

      await _prefs.remove(bundleKey);
      await _prefs.remove(appliedAtKey);
      await _prefs.remove(lastVersionKey);
      await _prefs.remove(previousKey);
      return {
        'ok': errors.isEmpty,
        'reverted': true,
        'changes': changes,
        'errors': errors,
        'font': effectiveFontState(),
      };
    } catch (error) {
      return {'ok': false, 'error': '$error'};
    }
  }

  Map<String, Object?> effectiveFontState() {
    final unified = _prefsState.unifiedReadingFontSize;
    final style = _prefsState.topicCardStyle;
    final uiStyle = _themeState.uiStyle;
    final isMojian = uiStyle == UiStyle.mojian;
    final homeTitle = unified ?? (isMojian ? style.titleFontSize + 1.5 : style.titleFontSize);

    double postBase = isMojian ? 15 : 14;
    double postBody = unified ?? postBase * _prefsState.contentFontScale;
    final context = navigatorKey.currentContext;
    if (context != null) {
      final theme = Theme.of(context);
      final baseStyle = MojianTheme.postBodyStyle(
        theme,
        1.0,
        applyUnified: false,
      );
      if (baseStyle?.fontSize != null) {
        postBase = baseStyle!.fontSize!;
      }
      final currentStyle = MojianTheme.postBodyStyle(
        theme,
        _prefsState.contentFontScale,
        applyUnified: false,
      );
      if (unified == null && currentStyle?.fontSize != null) {
        postBody = currentStyle!.fontSize!;
      }
    }

    return {
      'unified': unified != null,
      'unified_sp': unified,
      'home_title_sp': _round(homeTitle),
      'post_body_sp': _round(postBody),
      'equal': _round(homeTitle) == _round(postBody),
      'home_title_setting_sp': style.titleFontSize,
      'content_font_scale': _prefsState.contentFontScale,
      'post_base_sp': _round(postBase),
      'ui_style': uiStyle.name,
      'theme_mode': _themeState.mode.name,
    };
  }

  Future<void> _savePreviousSnapshotOnce() async {
    if (_prefs.containsKey(previousKey)) return;
    final flags = <String, Object?>{
      'homeRefreshButton': _prefsState.homeRefreshButton,
      'homeFabRefreshOnScrollUp': _prefsState.homeFabRefreshOnScrollUp,
      'autoPanguSpacing': _prefsState.autoPanguSpacing,
      'displayPanguSpacing': _prefsState.displayPanguSpacing,
      'longPressPreview': _prefsState.longPressPreview,
      'showSignatures': _prefsState.showSignatures,
      'showTopicCreationTime': _prefsState.showTopicCreationTime,
      'defaultExpandReplies': _prefsState.defaultExpandReplies,
    };
    final snapshot = <String, Object?>{
      'topicCard': _prefsState.topicCardStyle.toJsonString(),
      'contentFontScale': _prefsState.contentFontScale,
      'unifiedReadingFontSize': _prefsState.unifiedReadingFontSize,
      'themeMode': _themeState.mode.name,
      'uiStyle': _themeState.uiStyle.name,
      'flags': flags,
    };
    await _prefs.setString(previousKey, jsonEncode(snapshot));
  }

  Future<void> _applyFonts(
    Map<String, dynamic> fonts,
    List<String> changes,
    List<String> errors,
  ) async {
    final notifier = container.read(preferencesProvider.notifier);
    try {
      final unified = _asDouble(fonts['unifiedSp']);
      if (unified != null) {
        await notifier.setUnifiedReadingFontSize(unified);
        changes.add('fonts.unifiedSp=$unified');
      } else if (fonts['unify'] == true) {
        final target =
            _asDouble(fonts['homeTitleSp']) ??
            _asDouble(fonts['postBodySp']) ??
            _prefsState.unifiedReadingFontSize ??
            effectiveFontState()['home_title_sp'] as double?;
        if (target != null) {
          await notifier.setUnifiedReadingFontSize(target);
          changes.add('fonts.unify=${_round(target)}');
        }
      }
      if (fonts['unify'] == false) {
        await notifier.setUnifiedReadingFontSize(null);
        changes.add('fonts.unify=false');
      }

      final homeTitle = _asDouble(fonts['homeTitleSp']);
      if (homeTitle != null && fonts['unify'] != true && unified == null) {
        final next = _prefsState.topicCardStyle.copyWith(
          titleFontSize: homeTitle.clamp(13.0, 18.0),
        );
        await notifier.setTopicCardStyle(next);
        changes.add('fonts.homeTitleSp=$homeTitle');
      }

      final scale = _asDouble(fonts['contentScale']);
      if (scale != null) {
        await notifier.setContentFontScale(scale);
        changes.add('fonts.contentScale=$scale');
      }

      final postBodySp = _asDouble(fonts['postBodySp']);
      if (postBodySp != null && fonts['unify'] != true) {
        final base = (effectiveFontState()['post_base_sp'] as num).toDouble();
        final targetScale = base <= 0 ? 1.0 : postBodySp / base;
        await notifier.setContentFontScale(targetScale);
        changes.add('fonts.postBodySp=$postBodySp');
      }
    } catch (error) {
      errors.add('fonts: $error');
    }
  }

  Future<void> _applyTheme(
    Map<String, dynamic> theme,
    List<String> changes,
    List<String> errors,
  ) async {
    try {
      final modeRaw = theme['mode']?.toString();
      if (modeRaw != null) {
        final mode = _parseThemeMode(modeRaw);
        if (mode == null) {
          errors.add('theme.mode 不支持: $modeRaw');
        } else {
          await container.read(themeProvider.notifier).setThemeMode(mode);
          changes.add('theme.mode=$modeRaw');
        }
      }
      final styleRaw = theme['uiStyle']?.toString();
      if (styleRaw != null) {
        final style = _parseUiStyle(styleRaw);
        if (style == null) {
          errors.add('theme.uiStyle 不支持: $styleRaw');
        } else {
          await container.read(themeProvider.notifier).setUiStyle(style);
          changes.add('theme.uiStyle=$styleRaw');
        }
      }
      final familyRaw = theme['fontFamily']?.toString();
      if (familyRaw != null) {
        final family = _parseFontFamily(familyRaw);
        if (family == null) {
          errors.add('theme.fontFamily 只支持 system/miSans: $familyRaw');
        } else {
          await container.read(themeProvider.notifier).setFontFamily(family);
          changes.add('theme.fontFamily=$familyRaw');
        }
      }
      final serif = theme['serifTitles'];
      if (serif is bool) {
        await container.read(themeProvider.notifier).setMojianSerifTitles(serif);
        changes.add('theme.serifTitles=$serif');
      }
    } catch (error) {
      errors.add('theme: $error');
    }
  }

  Future<void> _applyTopicCard(
    Map<String, dynamic> card,
    List<String> changes,
    List<String> warnings,
    List<String> errors,
  ) async {
    try {
      final current = _prefsState.topicCardStyle;
      var next = current;
      if (card.containsKey('titleFontSize')) {
        final value = _asDouble(card['titleFontSize']);
        if (value != null) {
          next = next.copyWith(titleFontSize: value.clamp(13.0, 18.0));
        }
      }
      if (card.containsKey('maxCollapsedLines')) {
        final value = _asInt(card['maxCollapsedLines']);
        if (value != null) {
          next = next.copyWith(maxCollapsedLines: value.clamp(1, 3));
        }
      }
      for (final key in const [
        'showAuthor',
        'showTags',
        'showReplies',
        'showLikes',
        'showViews',
        'animatedAvatar',
        'showExcerpt',
        'showImages',
        'allowExcerptFetch',
      ]) {
        final value = card[key];
        if (value is bool) {
          next = _copyCardBool(next, key, value);
        }
      }
      final layout = card['avatarLayout']?.toString();
      if (layout != null) {
        TopicCardAvatarLayout? parsed;
        for (final value in TopicCardAvatarLayout.values) {
          if (value.name == layout) {
            parsed = value;
            break;
          }
        }
        if (parsed == null) {
          warnings.add('topicCard.avatarLayout 忽略未知值: $layout');
        } else {
          next = next.copyWith(avatarLayout: parsed);
        }
      }
      if (next != current) {
        await container
            .read(preferencesProvider.notifier)
            .setTopicCardStyle(next);
        changes.add('topicCard');
      }
    } catch (error) {
      errors.add('topicCard: $error');
    }
  }

  TopicCardStyle _copyCardBool(
    TopicCardStyle style,
    String key,
    bool value,
  ) {
    return switch (key) {
      'showAuthor' => style.copyWith(showAuthor: value),
      'showTags' => style.copyWith(showTags: value),
      'showReplies' => style.copyWith(showReplies: value),
      'showLikes' => style.copyWith(showLikes: value),
      'showViews' => style.copyWith(showViews: value),
      'animatedAvatar' => style.copyWith(animatedAvatar: value),
      'showExcerpt' => style.copyWith(showExcerpt: value),
      'showImages' => style.copyWith(showImages: value),
      'allowExcerptFetch' => style.copyWith(allowExcerptFetch: value),
      _ => style,
    };
  }

  Future<void> _applyFlags(
    Map<String, dynamic> flags,
    List<String> changes,
    List<String> errors,
  ) async {
    final notifier = container.read(preferencesProvider.notifier);
    Future<void> setBool(
      String key,
      bool value,
      Future<void> Function(bool) setter,
    ) async {
      await setter(value);
      changes.add('flags.$key=$value');
    }

    try {
      for (final entry in flags.entries) {
        if (entry.value is! bool) continue;
        final value = entry.value as bool;
        switch (entry.key) {
          case 'homeRefreshButton':
            await setBool(
              entry.key,
              value,
              notifier.setHomeRefreshButton,
            );
            break;
          case 'homeFabRefreshOnScrollUp':
            await setBool(
              entry.key,
              value,
              notifier.setHomeFabRefreshOnScrollUp,
            );
            break;
          case 'autoPanguSpacing':
            await setBool(entry.key, value, notifier.setAutoPanguSpacing);
            break;
          case 'displayPanguSpacing':
            await setBool(entry.key, value, notifier.setDisplayPanguSpacing);
            break;
          case 'longPressPreview':
            await setBool(entry.key, value, notifier.setLongPressPreview);
            break;
          case 'showSignatures':
            await setBool(entry.key, value, notifier.setShowSignatures);
            break;
          case 'showTopicCreationTime':
            await setBool(
              entry.key,
              value,
              notifier.setShowTopicCreationTime,
            );
            break;
          case 'defaultExpandReplies':
            await setBool(
              entry.key,
              value,
              notifier.setDefaultExpandReplies,
            );
            break;
          case 'anonymousShare':
            await setBool(entry.key, value, notifier.setAnonymousShare);
            break;
          case 'portraitLock':
            await setBool(entry.key, value, notifier.setPortraitLock);
            break;
          case 'fullscreenSwipeBack':
            await setBool(
              entry.key,
              value,
              notifier.setFullscreenSwipeBack,
            );
            break;
          default:
            errors.add('flags.${entry.key} 未注册');
        }
      }
    } catch (error) {
      errors.add('flags: $error');
    }
  }

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }

  static double? _asDouble(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static ThemeMode? _parseThemeMode(String value) {
    return switch (value.toLowerCase()) {
      'system' => ThemeMode.system,
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => null,
    };
  }

  static UiStyle? _parseUiStyle(String value) {
    return switch (value.toLowerCase()) {
      'mojian' => UiStyle.mojian,
      'classic' => UiStyle.classic,
      'claude' => UiStyle.claude,
      'vscode' => UiStyle.vscode,
      _ => null,
    };
  }

  static AppFontFamily? _parseFontFamily(String value) {
    return switch (value.toLowerCase()) {
      'system' => AppFontFamily.system,
      'misans' => AppFontFamily.miSans,
      _ => null,
    };
  }

  static double _round(num value) => (value * 10).round() / 10;
}
