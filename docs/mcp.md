# CFluxDo MCP 分支说明

本 fork 在 [1molchuan/CFluxDo](https://github.com/1molchuan/CFluxDo) 的基础上增加了应用内 MCP 服务、统一字号、热更新、GitHub Actions 编译与上游自动同步。

- Fork：<https://github.com/u-9v/CFluxDo>
- 分支：`main`
- 包名：`com.github.u9v.cfluxdo`（显示名 `CFluxDo MCP`）
- 最低要求：Android 手机 / 模拟器；arm64-v8a APK

## 1. 与主仓库 App 共存

| 应用 | applicationId |
|---|---|
| 官方 FluxDO | `com.github.lingyan000.fluxdo` |
| 原 CFluxDo | `com.github.molchuan.cfluxdo` |
| 本 MCP 分支 | `com.github.u9v.cfluxdo` |

三者签名与包名均不同，可同时安装。安装本分支不会覆盖手机上的 CFluxDo 正式版。

## 2. 连接 MCP

MCP 服务只监听 `127.0.0.1`，默认端口 `19000`，默认令牌 `cfluxdo-mcp`。在手机上打开 App 后，用 adb 做端口转发：

```bash
adb forward tcp:19000 tcp:19000
curl -s http://127.0.0.1:19000/health
```

MCP 客户端配置（Streamable HTTP）：

```json
{
  "mcpServers": {
    "cfluxdo": {
      "type": "http",
      "url": "http://127.0.0.1:19000/mcp",
      "headers": {
        "Authorization": "Bearer cfluxdo-mcp"
      }
    }
  }
}
```

端口和令牌可在 App 内「设置 → 基本设置 → MCP 服务」修改。修改令牌后请同步更新客户端配置。

> 安全边界：只监听回环地址，且必须带 Bearer 令牌。不要把端口暴露到公网；不要在多用户设备上使用默认令牌。

## 3. 工具列表

| 工具 | 作用 |
|---|---|
| `cfluxdo_status` | 版本、路由、tab、主题、字号、MCP/热更新状态 |
| `cfluxdo_ui_snapshot` | 读取语义树（文本、bounds、动作、焦点），可附带截图 |
| `cfluxdo_ui_screenshot` | 应用窗口 PNG（base64） |
| `cfluxdo_ui_tap` | 按 node_id / 文本 / 坐标点击，支持长按 |
| `cfluxdo_ui_swipe` | 滑动 |
| `cfluxdo_ui_scroll` | 列表滚动 |
| `cfluxdo_ui_input` | 向聚焦输入框写文字（不唤起系统输入法） |
| `cfluxdo_ui_back` | 返回 |
| `cfluxdo_navigate` | 切换 tab；打开设置/搜索/话题 |
| `cfluxdo_settings_list/get/set` | 读写常用设置 |
| `cfluxdo_font_get` | 读取首页标题/正文实际字号、是否统一 |
| `cfluxdo_font_set` | 分别设置首页/正文，或统一 |
| `cfluxdo_font_unify` | 首页标题与帖子正文严格同号 |
| `cfluxdo_hot_update_apply/status/revert/load` | 热更新界面配置 |
| `cfluxdo_update_check/install/status` | 检查/下载/安装 `ci-latest` APK |
| `cfluxdo_toast` | 在手机上给机主弹提示 |

### 3.1 完整控制的边界

- **UI 自动化**：语义树 + 合成指针事件，可操作任意可见控件；不依赖 adb，也不碰系统输入法。
- **业务动作**：tab 切换、设置页、搜索页、话题详情页有直接入口；其余业务动作通过 `ui_snapshot` → `ui_tap` → `ui_input` 完成。
- **系统级操作**：安装 APK 会拉起系统安装器，必须由机主点“安装”；MCP 不代点系统弹窗。

## 4. 字号统一（为后续 AI 操作准备）

### 4.1 为什么需要统一覆盖

CFluxDo 原来有两套独立字号：

- 首页话题卡标题：`TopicCardStyle.titleFontSize`（默认 15sp；墨笺风格实际再 +1.5sp）
- 帖子正文：`contentFontScale`（0.8~1.4，墨笺实际基础 15sp）

只改其中一个，两处不会同步。本分支新增 `unifiedReadingFontSize`：

- 非 null 时，首页话题卡标题与帖子正文**都直接使用该 sp**；
- 不再叠加墨笺的 `+1.5` 或 `15/14` 换算；
- 持久化键：`pref_unified_reading_font_size`。

### 4.2 MCP 调用

```json
{"name":"cfluxdo_font_unify","arguments":{"sp":16}}
```

返回中的 `font` 字段会给出：

```json
{
  "unified": true,
  "unified_sp": 16.0,
  "home_title_sp": 16.0,
  "post_body_sp": 16.0,
  "equal": true,
  "home_title_setting_sp": 15.0,
  "content_font_scale": 1.0,
  "post_base_sp": 15.0,
  "ui_style": "mojian",
  "theme_mode": "system"
}
```

`equal=true` 才表示两处实际渲染字号一致。可设置范围 10~32sp；首页标题滑块仍是 13~18sp，统一覆盖不受这个滑块限制。

取消统一：

```json
{"name":"cfluxdo_font_set","arguments":{"target":"unified","sp":null}}
```

或在 `cfluxdo_settings_set` 里把 `reading.unifiedSp` 设为 `null`。

### 4.3 分别控制

```json
{"name":"cfluxdo_font_set","arguments":{"target":"home","sp":16}}
{"name":"cfluxdo_font_set","arguments":{"target":"post","scale":1.1}}
```

手动改首页标题字号或正文缩放会清掉统一覆盖，避免“设置了却没反应”。

## 5. 热更新

### 5.1 配置热更新（无需重装）

`cfluxdo_hot_update_apply` 接收一个 JSON 补丁，立即应用并持久化；App 下次启动会自动重放：

```json
{
  "version": "2026-12-13.1",
  "note": "AI 调整阅读体验",
  "fonts": {"unifiedSp": 16},
  "theme": {"mode": "dark", "uiStyle": "mojian"},
  "topicCard": {"showExcerpt": true, "maxCollapsedLines": 3},
  "flags": {"homeRefreshButton": true}
}
```

支持字段：

- `fonts.unifiedSp`（10~32）/ `fonts.unify` / `fonts.homeTitleSp` / `fonts.contentScale` / `fonts.postBodySp`
- `theme.mode`（system/light/dark）、`theme.uiStyle`（mojian/classic/claude/vscode）、
  `theme.fontFamily`（system/miSans）、`theme.serifTitles`
- `topicCard.*`：`titleFontSize`、`maxCollapsedLines`、`avatarLayout`、`showAuthor`、
  `showTags`、`showReplies`、`showLikes`、`showViews`、`showExcerpt`、`showImages`、
  `allowExcerptFetch`、`animatedAvatar`
- `flags.*`：`homeRefreshButton`、`homeFabRefreshOnScrollUp`、`autoPanguSpacing`、
  `displayPanguSpacing`、`longPressPreview`、`showSignatures`、`showTopicCreationTime`、`defaultExpandReplies`、
  `anonymousShare`、`portraitLock`、`fullscreenSwipeBack`

回滚：

```json
{"name":"cfluxdo_hot_update_revert"}
```

从 URL 加载：

```json
{"name":"cfluxdo_hot_update_load","arguments":{"url":"https://example.com/cfluxdo-patch.json"}}
```

> 说明：这是“配置/UI 热更新”，不是替换 Dart 代码。需要新代码时走下一节的 APK OTA；Android 正式包无法在运行时替换 Dart 代码。

### 5.2 APK OTA

GitHub Actions 每次 `main` 构建都会更新 `ci-latest` Release：

```json
{"name":"cfluxdo_update_check"}
{"name":"cfluxdo_update_install"}
```

`update_install` 下载匹配设备 ABI 的 APK 并拉起系统安装器；需要机主在手机上确认。签名由仓库 Secrets 固定，后续 CI 包可覆盖安装。

## 6. GitHub Actions 编译

工作流：`.github/workflows/android-ci.yml`

- Flutter 3.47.9、Java 17、Android NDK 27.3.13750724（r27d）
- Rust targets：`aarch64-linux-android`、`armv7-linux-androideabi`
- `cargo-ndk` 编译 `core/doh_proxy`，再 `flutter build apk --target-platform android-arm64`
- 产物：`CFluxDo-MCP-<run_number>-arm64-v8a.apk` + `SHA256SUMS.txt`
- `main` 推送自动更新 `ci-latest` Release（prerelease）

签名 Secrets：

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

未配置时回退到 runner 的 debug 签名（不推荐，跨 runner 无法覆盖安装）。

## 7. 上游自动同步

工作流：`.github/workflows/sync-upstream.yml`

- 每天 03:17 UTC 定时 + 手动触发
- `git fetch upstream main` 后 `git merge --no-edit -X ours upstream/main`
- 非冲突的上游改动正常合入；冲突块优先保留本 fork 的 MCP/包名/CI 改动
- 合并失败会中止并开 issue，不会把半成品推上 `main`

MCP 功能尽量放在独立文件（`lib/services/mcp/`、`lib/models/reading_font_scope.dart`、`lib/pages/mcp_settings_page.dart`），对上游文件的改动只有少量 hook（main.dart、preferences、theme、设置入口、包名），降低同步冲突面。

## 8. 已验证 / 未验证

已验证：

- Star / fork
- 应用内 MCP JSON-RPC（initialize / tools/list / tools/call）
- status / UI snapshot / screenshot / tap / navigate
- `font_unify` 与 `font_get` 的 `equal=true`
- 热更新 apply / status / revert
- 与已安装的 `com.github.molchuan.cfluxdo` 共存

登录态限制：

- 话题列表、帖子详情、发帖/回复需要 linux.do 账号登录。CI 包是全新包名，不能复用已安装 CFluxDo 的登录态；这部分需要机主在本分支 App 内登录后验证。
