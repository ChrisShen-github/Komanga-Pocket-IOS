# Komanga Pocket 接手文档

## 当前基线

- 交接日期为 2026-12-03。最新已通过模拟器验收并下发真机的应用代码为 `69f126e493eaf94cd61170182dda60feb43bb265`。[GitHub 应用基线](https://github.com/ChrisShen-github/Komanga-Pocket/commit/69f126e493eaf94cd61170182dda60feb43bb265)
- 工程是原生 Swift／SwiftUI iOS 应用，iPhone 优先，兼容 iPad。当前版本 `0.1.0`、构建号 `1`、最低 iOS／iPadOS 17，Bundle ID 为 `com.chrisshen.komangapocket`。「关于」显示作者「菜菜子」。
- Windows 工作目录为 `D:\PythonProject\KomangaPocket`，代码通过 SSH 送到 Mac 构建。已验证的 Mac 环境为 Intel、macOS 15.8.3、Xcode 26.3。本轮分发方式是两台测试真机的 Debug 无线安装。
- [产品设计规范](docs/product-design.md) 用于了解产品定位和设计语言。运行行为和交付范围以当前源码及下方验证记录为准。

## 当前能用什么

| 范围 | 实际行为 |
| --- | --- |
| 首次启动和连接 | 直接进首页，从「首页」或「我的」点「添加 Komga 服务器」。支持 HTTPS 域名、账号密码或 API Key、多服务器配置及切换。地址可包含端口和反向代理子路径。 |
| 首页和漫画库 | 有继续阅读、最近入库、最近更新、服务器专题。漫画库支持网格、列表、封面密度、搜索、排序及按漫画库、作者、标签、阅读状态筛选。收藏夹保存在本机。 |
| 未连接界面 | 首页和漫画库共用同一个版式，英文 `Komanga Pocket` 字标、横线、分镜插画对齐。iPhone 标签栏与 iPad 侧栏都叫「漫画库」，入口使用原有书架图标。 |
| 漫画详情 | 展示系列封面、元数据、章节、阅读进度与收藏／下载状态，支持从已有进度续读及进入相邻章节。 |
| 阅读器 | 单页、双页、连续滚动、左右阅读方向、分页宽高适配、缩放、亮度、阅读背景、章节切换、进度条、书签。中央点按开合浮层，漫画页的尺寸与位置保持一致。 |
| 翻页手势 | 「阅读设置」和「我的 → 阅读偏好」共用同一套偏好。单页／双页可以选滑动、点按或关闭翻页手势。滑动时当前页跟手移动并露出相邻页，短拖回弹，达到距离或速度条件才翻页。点按宽度两侧对称，默认每侧 15%，可选 10%、15%、20%、27%。 |
| 我的 | 顶部直接进入设置分组。已连接时可看阅读历史与统计、下载、收藏和缓存。阅读历史显示对应作品封面，日期固定为中文年月日和 24 小时制。 |
| 离线 | 下载以章节为单位，页图保存在 iOS 设备本地。队列可以跨重启恢复，按缺失页继续。已完整保存的章节可以断网阅读，进度待联网同步。 |

## 找代码

| 入口 | 位置 |
| --- | --- |
| App 启动、主题和全局连接表单 | [KomangaPocketApp.swift](KomangaPocket/App/KomangaPocketApp.swift) |
| iPhone 标签栏、iPad 侧栏、漫画库刷新及阅读器入口 | [PocketCollectionTabs.swift](KomangaPocket/Features/Catalog/PocketCollectionTabs.swift) |
| 首页、漫画库和未连接公用版式 | [CatalogViews.swift](KomangaPocket/Features/Catalog/CatalogViews.swift) |
| 「我的」、阅读历史、关于 | [PocketTabs.swift](KomangaPocket/App/PocketTabs.swift) |
| Komga 请求、连接状态和凭据 | [KomgaClient.swift](KomangaPocket/Networking/KomgaClient.swift)、[ConnectionModel.swift](KomangaPocket/Features/Connection/ConnectionModel.swift)、[ConnectionStore.swift](KomangaPocket/Persistence/ConnectionStore.swift) |
| 阅读器浮层、手势偏好、页图视图 | [PocketReaderViews.swift](KomangaPocket/Features/Reader/PocketReaderViews.swift)、[PocketReaderNavigationPreferences.swift](KomangaPocket/Features/Reader/PocketReaderNavigationPreferences.swift)、[PocketReaderPageContent.swift](KomangaPocket/Features/Reader/PocketReaderPageContent.swift) |
| 页图预取、进度同步及本地记录 | [PocketPagePipeline.swift](KomangaPocket/Features/Reader/PocketPagePipeline.swift)、[PocketReadingModel.swift](KomangaPocket/Features/Reader/PocketReadingModel.swift)、[PocketReadingStore.swift](KomangaPocket/Persistence/PocketReadingStore.swift) |
| 下载队列、后台执行和媒体缓存 | [PocketDownloadModel.swift](KomangaPocket/Features/Downloads/PocketDownloadModel.swift)、[PocketDownloadExecution.swift](KomangaPocket/Features/Downloads/PocketDownloadExecution.swift)、[PocketMediaStore.swift](KomangaPocket/Persistence/PocketMediaStore.swift) |
| 主题、封面组件及品牌图 | [PocketTheme.swift](KomangaPocket/Design/PocketTheme.swift)、[PocketArtworkView.swift](KomangaPocket/Design/PocketArtworkView.swift)、[Assets.xcassets](KomangaPocket/Assets.xcassets) |

### 修改时要保留的行为

- 凭据由 Keychain 保存。目录、封面、下载、历史和进度按规范化的服务器地址与 Komga 账号 ID 隔离。目录和封面放在 Caches，离线章节放在 Application Support。测试时使用自己的 Komga 配置，凭据及私有连接信息留在本机。
- **封面和正文分开取。** 漫画库、详情和历史走 Komga 系列缩略图及封面缓存，正文走章节页图。Komga 默认生成的封面有时取自原书页面，排查时先对比服务端封面。系统桌面和连接表单用同一个 App 图标，未连接分镜是单独的资源。
- **启动先恢复本机数据。** 漫画库恢复快照后再刷新，条件合适时按水位增量合并。接口不支持、漫画库范围变化、条目计数不符或距全量刷新满 24 小时时走分页全量。封面在连接后随前台使用静默预热，离开漫画库页面可以继续，进入阅读器时暂停。
- **把本地进度和服务器同步分开。** 实际显示的页稳定约 350 毫秒后上报给进度模型，记录先落本机。持续阅读时合并服务器写入，默认间隔 15 秒。退出、切后台或完成阅读会尝试及时提交。失败保留待同步记录，连接恢复可重试。跨端进度冲突有选择入口，重读保留已读状态。
- 翻页预览复用页图管线与缓存。提前加载可选关闭、4 页、8 页或 12 页，默认 8 页。开启时准备相邻页，关闭后仍可按用户当下的拖动请求邻页。旧版的两个手势开关会迁移到单一手势模式，原来只开点按的用户继续用点按，两个开关都开的用户使用滑动。
- 下载完成依据本机页图与清单，清封面缓存和删除下载是两种操作。iOS 26 在符合系统条件时尝试继续处理后台下载。任务被系统中断时保存进度，回到前台后续传缺失页。

## 从 Windows 构建到 Mac

1. Windows 安装 OpenSSH 客户端，Mac 开启「远程登录」，并打开过完整的 Xcode。现用 Mac 的 Xcode 在 `~/Desktop/Xcode.app`，脚本也会检查 `/Applications` 和 `~/Applications`。
2. 已配置 SSH 密钥时，用项目根目录的本机文件 `preview.local.psd1` 提供 `MacHost`、`IdentityFile`、`KnownHostsFile`。该文件和 `.mac-build/` 已被 Git 忽略。更换 Mac 后先核对 SSH 指纹。密码在系统 SSH 提示中手动输入。
3. 在项目根目录执行下面的构建命令。每次将当前工作区打成源码包，传到独立 Mac 构建目录，因此设备版要使用同一次运行打印的 `Mac workspace`。

```powershell
# 普通模拟器构建和未连接首页浅色、深色截图
.\tools\MacBuild.ps1

# 同时运行阅读进度、目录缓存、封面预热、离线下载和预取检查
.\tools\MacBuild.ps1 -ReadingChecks

# 输出内置演示的首页、漫画库、详情、阅读器和我的截图
.\tools\MacBuild.ps1 -DemoScreens

# 使用可见命令行手动输入 SSH 登录密码
.\Komanga-Mac-Build.cmd -MacTarget developer@mac-host.local -UsePassword -ReadingChecks
```

构建输出在项目内 `.mac-build/<运行编号>/`，最新编号见 `.mac-build/latest-run.txt`。先看 `build-summary.txt` 和 `status.txt`，定位 Mac 目录看 `Mac workspace` 行。原始 `remote.log` 包含截图的 Base64 数据，查日志时按关键字筛选即可。命令行通过 `xcodebuild` 调用 Xcode 工具链。需要图形窗口时，在 Mac 上打开本次构建目录里的 `KomangaPocket.xcodeproj`。

`-ReadingChecks` 执行四组本机回归检查。[KomgaReadSmoke.swift](tests/KomgaReadSmoke.swift) 是独立的官方演示服务器只读检查，需要显式启用 `--official-demo`。

### 模拟器验收

- 复用 Mac 上已有的 iPhone 和 iPad Pro 模拟器，按顺序验收。涉及界面时，实际点相应入口并查看截图，至少检查改动相关的两个设备尺寸。
- Debug 可用启动参数 `--pocket-preview reader` 直接打开演示阅读器，添加 `--pocket-reader-settings` 可直接打开阅读设置。无预览参数就是正常启动。
- 本轮重点验收用例为切换滑动／点按、分别检查默认 15% 和 27%、重启后偏好保留、短拖时相邻页进入画面且松手回弹、长拖翻页、进度条仍可跳页、开合时画幅与位置一致。
- 给用户手动截图时留着当前 iPad 模拟器。交回后关闭本次启动的设备。模拟器截图用 `simctl io`，它直接读取设备画面；Mac 通过 SSH 抓桌面时可能只拿到桌面背景和菜单栏。

```bash
xcrun simctl list devices booted
xcrun simctl io "<模拟器 UDID>" screenshot reader.png
xcrun simctl shutdown "<模拟器 UDID>"
```

## 签名与无线真机安装

两台测试设备已通过 Xcode 配对过。日常安装时，在 Mac 上保持设备可达，用 `xcrun devicectl list devices` 确认设备。此流程在具备 Apple 开发签名权限的 Mac 登录会话中执行，本项目用 Mac 桌面 Terminal 构建，以便访问登录钥匙串。Windows 模拟器脚本负责构建模拟器版和回传截图，真机签名另跑以下步骤。

```bash
cd "<本次 Mac workspace>"
export DEVELOPER_DIR="$HOME/Desktop/Xcode.app/Contents/Developer"
export KP_TEAM_ID="<项目开发团队 ID>"

xcodebuild -project KomangaPocket.xcodeproj -scheme KomangaPocket \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath "$PWD/Build-Device" -allowProvisioningUpdates \
  "DEVELOPMENT_TEAM=$KP_TEAM_ID" CODE_SIGN_STYLE=Automatic build

app="$PWD/Build-Device/Build/Products/Debug-iphoneos/KomangaPocket.app"
codesign --verify --deep --strict "$app"
xcrun devicectl list devices
xcrun devicectl --timeout 50 device install app --device "<iPhone 设备标识>" "$app"
xcrun devicectl --timeout 50 device install app --device "<iPad 设备标识>" "$app"
xcrun devicectl device info details --device "<设备标识>"
```

两台分别看到 `App installed` 才算下发完成，设备详情里的 `localNetwork` 是无线传输的核对项。签名描述文件缺少某台设备时，将构建目标改为 `platform=iOS,id=<硬件 UDID>`，加上 `-allowProvisioningDeviceRegistration` 重新构建，再重试安装。保持 Bundle ID 一致以覆盖更新。完成后关闭本次打开的编译终端和模拟器，用户还要截图时保留对应的模拟器。

## 已验证与接下来需要实测的事

| 记录 | 结果 |
| --- | --- |
| 69f126e 应用基线 | Mac 构建通过。阅读进度、断网重开、冲突、阅读频率、增量刷新、封面缓存、预取、下载队列恢复等自动检查通过。 |
| iPhone 和 iPad 模拟器 | iPhone 17 Pro 与 13 英寸 iPad Pro（M5）上的手势、宽度保存、进度条开合和跳页均通过。两端进度条开合前后的漫画中心区域像素差均为 0。 |
| 两台真机 | 2026-12-03 确认 iPhone 15 Pro Max 与 11 英寸 iPad Pro（M4）通过 Wi-Fi 安装成功。安装成功与用户实际读漫画时的手感分别记录。 |
| 上一轮界面验收 | `7343c2e` 确认未连接的两个页面标题和横线坐标一致，「我的」去掉大标题，「关于」显示作者，阅读历史在英文系统中仍显示中文日期及封面。 |
| 本机证据 | 本项目 Windows 的 `.mac-build/20261203-204841-910/` 含构建摘要、临时 XCTest 导出的两端截图。界面上一轮记录在 `.mac-build/20261203-202328-006/`。这些目录不随仓库传递。 |

- 交互检查用内置演示漫画。实际 Komga 的大库冷启动、缺封面、慢网快速连翻、长章节下载后断网续读和多端冲突，需要用自己的库继续实测。性能排查先分别记录目录接口、系列缩略图、章节页图的耗时。
- 阅读模式、方向和适配方式目前是全局偏好。按作品记忆是待讨论项。
- 当前是逐页漫画阅读，EPUB 条目需要另行支持。Komga 增量接口能力随版本不同，必要时使用项目已有的全量回退。

## 提交流程

重大改动单独提交并推送到 GitHub，方便回退。提交前核对仅包含本次变更，记录源码提交、测试设备、实际截图和真机安装结果。项目内的临时构建和截图放 `.mac-build/`，SSH 配置、密钥、签名材料、真实漫画库内容和用户截图留在本机。交接时先核对当前 Git 状态及设备状态，再从本文件的验证基线继续。
