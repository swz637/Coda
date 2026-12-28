# Coda iOS「正在播放」桌面小组件（基于 v0.1.7）

分支：`ios-nowplaying-widget`（Fork：`swz637/Coda`）。

## 功能

- 支持**小号（systemSmall）**和**中号（systemMedium）**桌面小组件。
- 显示当前歌曲封面、歌名、歌手、播放/暂停状态、进度条、收藏状态。
- 三个交互按钮（`AudioPlaybackIntent`，后台在 Coda 主 App 进程执行，不弹开界面）：
  - **暂停 / 继续播放**：`PlayerService.togglePlayPause()`
  - **下一首**：`PlayerService.next()`
  - **收藏 / 取消收藏**：`AccountStore.toggleLike(trackID:)`
- 按钮交互需要 **iOS 17+**（`AudioPlaybackIntent` 与交互式小组件按钮的系统要求）。

## 代码结构与原理

| 文件 | 作用 |
| --- | --- |
| `Sources/Coda/Core/Widget/NowPlayingWidgetBridge.swift` | `CodaCore` 内的小组件事务桥：把播放快照 JSON 和压缩封面 JPEG 写入 App Group 共享目录；挂载在 `NowPlayingManager` 更新点；执行三个按钮动作。 |
| `Sources/Coda/Core/Player/NowPlayingManager.swift` | 新增 4 处轻量钩子（`attach`、`refreshLikeState`、`updateElapsed` 节流、`clear`），macOS 不编译这些代码。 |
| `ios/SharedWidget/NowPlayingWidgetIntents.swift` | 同时编进主 App（`CodaIOS`）与扩展（`CodaWidgets`）的 3 个 `AudioPlaybackIntent` 定义；扩展端用 `CODA_WIDGET_EXTENSION` 宏跳过 CodaCore 符号引用，避免扩展链接播放器内核。 |
| `ios/CodaWidgets/` | WidgetKit 扩展 UI、快照读取器、`Info.plist`、`CodaWidgets.entitlements`。 |
| `ios/project.yml` 与 `ios/CodaIOS.xcodeproj` | 已用 XcodeGen 2.49.1 重新生成，`CodaWidgets.appex` 通过 `Embed` 阶段嵌入 `PlugIns/`（`dstSubfolderSpec = 13`）。 |

### App Group 与侧载兼容（重要）

- 未写死只查 `group.wow.caicai.coda`：运行时按顺序尝试候选并用系统接口 `containerURL(forSecurityApplicationGroupIdentifier:)` 验证（只有当前签名真正授权了该 Group 才会返回非空目录）：
  1. `Info.plist` 中 AltStore / SideStore 写入的 `ALTAppGroups`（数组或字典值）；
  2. 默认组名 `group.wow.caicai.coda`；
  3. 从 Bundle ID 推导的 `group.<bundleID>`（扩展自动去掉 `.widgets` 后缀）。
- 主 App 与小组件扩展运行同一套解析逻辑，Sideloadly 免费证书改写 Group ID 时两者也会选中同一个共享容器。
- 小组件不需要访问钥匙串（登录态由主 App 进程持有并执行操作）。

## 构建 IPA

### 方式一：Mac 原生「终端」本地构建（推荐）

在 Terminal.app 中进入仓库本分支目录后执行：

```bash
bash Scripts/build-ios-widget-ipa.sh
```

脚本自动准备 XcodeGen（无 Homebrew 也可）、生成工程、编译未签名 Release App、校验扩展已嵌入 `PlugIns` 并把 IPA 输出到 `~/Downloads/Coda-iOS-0.1.7-widget.ipa`。

> 注意：若在未关闭嵌套沙箱限制的自动化终端里直接调 `xcodebuild`，Xcode 包图解析（`Resolve Package Graph`）可能 0% CPU 卡死，因此请在原生 Terminal 中运行脚本。

### 方式二：GitHub Actions 云端构建

工作流 `.github/workflows/widget-ipa.yml` 在推送 `ios-nowplaying-widget` 分支或手动触发（Actions → Build iOS Widget IPA → Run workflow）时运行，编译通过后会更新 Release 标签 `widget-0.1.7` 并附上 `Coda-iOS-0.1.7-widget.ipa`（同时上传 Actions Artifact）。

## Sideloadly 安装要点

1. 在 Sideloadly 中打开 IPA，用 Apple ID 登录签名。
2. **不要修改 Bundle ID**（保持 `wow.caicai.coda`），覆盖安装可保留现有登录与歌单数据。
3. 确保**不要勾选** Sideloadly 的 **Remove Extensions / 移除扩展** 选项（否则小组件扩展会被删掉）。
4. 若免费 Apple ID 签名时提示 App Groups / 描述文件相关限制，可尝试使用付费开发者账号，或在 Sideloadly 的 Advanced Options 里让 Sideloadly 自动处理 App Groups；成功后长按桌面空白处 → 左上角 `+` → 搜索 **Coda** 添加小组件。

## 免费 Apple ID（无 App Groups）下的共享通道

个人免费开发者团队的描述文件不包含 App Groups 权限。此时主 App 与小组件会自动回退到**共享钥匙串**（keychain access group `<TeamID>.coda.nowplaying.bridge`，由 `embedded.mobileprovision` 中的 `application-identifier` 推导）同步快照和封面 JPEG（240px）。

- 主 App `NowPlayingManager` 已订阅 `PlayerService.$isPlaying`，暂停/播放会立刻写快照并 `reloadTimelines`，不依赖 8 秒进度节流。
- 波点插件曲目 ID 为负数哈希（`PlatformCatalogStore.identifier`），判断"有无曲目"必须用 `trackID != 0`，不能用 `> 0`。
- 在 Xcode 真机调试免费账号时，需要在 entitlements 中显式加入共享的 `keychain-access-groups`（第 1 项保留 App 默认组以保登录态，第 2 项为 `<TeamID>.coda.nowplaying.bridge`），并保持 Bundle ID 后缀与 Sideloadly 安装的一致（例如 `wow.caicai.coda.D5Q2N4A6W9`）才能覆盖安装。
