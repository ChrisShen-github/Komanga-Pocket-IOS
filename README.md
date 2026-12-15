<p align="center">
  <img src="KomangaPocket/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="112" height="112" alt="Komanga Pocket App 图标">
</p>

# Komanga Pocket IOS

Komanga Pocket 是给自建 Komga 漫画库用的 iPhone 和 iPad 阅读器。连上服务器就能翻封面、接着上次的位置读，也可以把章节提前下载到设备上。没有广告。

这是一个用 **Swift 6** 写的原生 iOS / iPadOS App。**SwiftUI** 负责界面，**UIKit** 负责阅读器的翻页和双指缩放。iPhone 用底部导航，iPad 的宽窗口会展开侧栏和更宽的漫画网格，两边都支持浅色和深色外观。

**0.1.15 · Build 16**　|　**iOS / iPadOS 17.0 起**

[查看安卓版](https://github.com/ChrisShen-github/Komanga-Pocket-Android)

## 下载

[下载 0.1.15 无签名 IPA](https://github.com/ChrisShen-github/Komanga-Pocket-IOS/releases/download/v0.1.15/Komanga-Pocket-IOS-0.1.15-Build16-unsigned.ipa) · [更新说明](https://github.com/ChrisShen-github/Komanga-Pocket-IOS/releases/tag/v0.1.15) · [查看所有版本](https://github.com/ChrisShen-github/Komanga-Pocket-IOS/releases)

安装到 iPhone 或 iPad 前，需要使用自己的开发证书签名。

## 截图

截图来自连接真实 Komga 服务器的模拟器。

### iPhone

| 首页 | 漫画库 | 作品详情 | 阅读器 |
| :---: | :---: | :---: | :---: |
| <a href="screenshots/iphone-home.png"><img src="screenshots/iphone-home.png" width="172" alt="iPhone 首页"></a> | <a href="screenshots/iphone-library.png"><img src="screenshots/iphone-library.png" width="172" alt="iPhone 上的六部漫画封面"></a> | <a href="screenshots/iphone-dress-up-detail.png"><img src="screenshots/iphone-dress-up-detail.png" width="172" alt="更衣人偶坠入爱河的 iPhone 详情页"></a> | <a href="screenshots/iphone-reader.png"><img src="screenshots/iphone-reader.png" width="172" alt="更衣人偶坠入爱河在 iPhone 阅读器中的实际漫画页"></a> |

### iPad 横屏

| 首页 | 漫画库 |
| :---: | :---: |
| <a href="screenshots/ipad-home.png"><img src="screenshots/ipad-home.png" width="344" alt="带左侧导航的 iPad 横屏首页"></a> | <a href="screenshots/ipad-library.png"><img src="screenshots/ipad-library.png" width="344" alt="iPad 横屏漫画库"></a> |

| 作品详情 | 阅读器 |
| :---: | :---: |
| <a href="screenshots/ipad-detail.png"><img src="screenshots/ipad-detail.png" width="344" alt="iPad 横屏作品详情和章节列表"></a> | <a href="screenshots/ipad-reader.png"><img src="screenshots/ipad-reader.png" width="344" alt="更衣人偶坠入爱河在 iPad 横屏阅读器中的实际漫画页"></a> |

## 连到你的漫画库

先准备一台设备能访问的 Komga 服务器。[Komga 安装说明](https://komga.org/docs/category/installation/)

1. 打开 App，在首页点「添加 Komga 服务器」。
2. 填写手机或平板能够访问的 Komga **HTTPS** 地址，例如 `https://manga.example.com`。按服务器配置选择账号密码或 API Key。
3. 连接后，从「漫画库」搜索作品，打开详情，选择一卷或一话开始读。账号需要有 Komga 的页面串流权限（`PAGE_STREAMING`）。

可以在「我的」管理多台服务器并切换。登录凭据保存在当前设备的钥匙串里。

## 平时怎么用

| 想做什么 | 在哪里操作 |
| --- | --- |
| 找一部漫画 | 「漫画库」可以按标题、作者或标签搜索，也能按来源、作者、标签和阅读状态筛选。布局可选封面网格或列表。 |
| 接着上次读 | 首页的「继续阅读」能回到当前章节。联网时，章节页码和已读状态会同步到 Komga。 |
| 换一种翻页方式 | 阅读时轻点屏幕中间打开工具栏。在阅读设置里选择单页、双页或连续滚动。单页和双页可选从右向左或从左向右，也可选滑动或边缘点按。 |
| 查页码或做书签 | 工具栏可跳页、切换章节和加书签。双指可以缩放画面。 |
| 出门前下载 | 在详情页打开章节右侧的更多菜单，选「下载章节」。等「我的 → 下载」显示完成，就可以离线读这一章。 |
| 阅读文字 EPUB | 从详情页打开 EPUB，轻点正文呼出工具栏。可切换章节、搜索正文和调整排版，长按文字可以高亮、加下划线或写笔记。 |

漫画阅读器会预载相邻页，也会缓存读过的页面。收藏夹、书签、标注和阅读统计保存在本机。

## 应用锁

在「我的 → 设置」里打开「应用锁」。这项设置默认关闭，iPhone 和 iPad 可以分别开启。

开启后，打开 App 或从后台切回来时需要验证身份。可以用面容 ID、触控 ID，也可以在锁屏页点「使用设备密码」。切到其他 App 时，后台预览会隐藏阅读内容，解锁后可以接着读。

## 技术栈

| 模块 | 实现 |
| --- | --- |
| 原生界面 | SwiftUI 根据窗口可用宽度调整导航和漫画网格。 |
| 阅读器 | UIKit 的 `UIScrollView` 处理漫画的跟手翻页和双指缩放。文字 EPUB 使用 Readium Swift Toolkit 渲染。 |
| 图片与离线 | 用 Swift Concurrency 预载相邻页，预解码并缓存图片供翻阅时复用。下载页用 ImageIO 校验。 |
| Komga 连接 | 通过 `URLSession` 读取漫画和同步进度，账号密码与 API Key 保存在系统钥匙串。 |
| 应用锁 | 使用 Apple 的 `LocalAuthentication` 和 `Security` 框架。设备密码由系统验证，App 不读取或保存密码。 |

## 从源码运行

需要一台 Mac。已验证的开发环境为 **Xcode 26.3**。

```sh
git clone --branch v0.1.15 https://github.com/ChrisShen-github/Komanga-Pocket-IOS.git
cd Komanga-Pocket-IOS
open KomangaPocket.xcodeproj
```

在 Xcode 选择 `KomangaPocket` 方案和 iPhone 或 iPad 模拟器，然后运行。装到自己的设备时，在 **Signing & Capabilities** 选择你的开发团队。如果需要独立的 Bundle Identifier，可以在工程根目录创建 `KomangaPocket.local.xcconfig`，例如下面这样。

```xcconfig
PRODUCT_BUNDLE_IDENTIFIER = com.example.komangapocket
```

## 遇到连接问题

- **进不了服务器**。先在同一台 iPhone 或 iPad 的浏览器打开填写的地址，检查 HTTPS、证书和反向代理是否正常。
- **能看到封面，点进去读不了**。检查 Komga 账号能否访问该库，以及是否允许页面串流。
- **已下载的章节有页读不出来**。在「我的 → 下载」查看章节状态。可以联网修复损坏的页面，服务器换过文件时也可以重新下载。

Komanga Pocket 是独立的 Komga 客户端。

## 开源许可证

Komanga Pocket 源码采用 [GNU 通用公共许可证第 3 版（GPL-3.0-only）](LICENSE)。

Komanga Pocket 的应用名称、App 图标和仓库中的漫画截图不在本项目的 GPL 授权范围内。截图中的漫画作品及封面版权归各自权利人。
