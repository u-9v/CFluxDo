/// 全局阅读字号统一覆盖。
///
/// 由 [PreferencesNotifier] 在启动与设置变更时写入。排版层（话题卡标题、
/// 帖子正文）直接读这里，保证 MCP 一次设置后两处严格同号，并且不需要把
/// 值逐层透传到每个排版调用点。
abstract final class ReadingFontScope {
  /// 统一字号（sp）；null 表示不覆盖，沿用各自原来的设置。
  static double? unifiedFontSize;

  /// 可设置的统一字号范围。上限同时受首页标题滑块（13~18）约束，
  /// 下限保证帖子正文缩放仍落在 0.8~1.4 的可见范围内。
  static const double minSp = 13.0;
  static const double maxSp = 18.0;

  static double clamp(double sp) => sp.clamp(minSp, maxSp).toDouble();
}
