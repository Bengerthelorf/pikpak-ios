# PikPak iOS

用 Swift 和 SwiftUI 编写的独立 PikPak 客户端，支持 iPhone、iPad 和 iOS 18 及以上系统。界面有简体中文、繁体中文和英语。请打开 [PikPak.xcodeproj](PikPak.xcodeproj) 并选择 **PikPak** 方案。

本项目把 [PikPak-Droid](https://github.com/Bengerthelorf/pikpak-droid/tree/7f081a9) 的工作流移到 iOS。参考了 [DanXi-swift](https://github.com/Bengerthelorf/DanXi-swift) 的分区导航和 [macIconChanger](https://github.com/Bengerthelorf/macIconChanger) 的视图与服务分层。服务协议对照 [pikpaktui](https://github.com/Bengerthelorf/pikpaktui/tree/c0bd635) 用 Swift 实现。详情见[设置位置与搜索词](Docs/Settings.md)、[迁移说明](Docs/Porting.md)、[原生控件与预览](Docs/NativeUI.md)和[设备验收清单](Docs/Validation.md)。

## 在 Mac 上运行

1. 推荐使用带 iOS 26 SDK 的 Xcode 26 或更新版本。工程使用 Xcode 16 引入的同步文件夹和 Swift 6 工具链，Swift 语言模式为 5。先让 Xcode 解析锁定的 SwiftSoup 2.15.1。此依赖仅用于解析资料源返回的文档。
2. 选择一台 iOS 18 或更新系统的模拟器，按 **⌘R**。首次启动可选“体验示例空间”，无需账号。模拟器基础流程不依赖 App Group 或本地 Go 工具链。
3. 真机签名时将 [Config/Local.xcconfig.example](Config/Local.xcconfig.example) 复制为 `Config/Local.xcconfig`。取消所需行的注释并填写自己的 `DEVELOPMENT_TEAM` 和唯一的 `BASE_BUNDLE_ID`。该本地文件已被 Git 忽略。请在开发者账号中为应用和三个扩展使用匹配的标识符和描述文件。
4. 登录时请输入自己的 PikPak 账号。应用支持系统密码自动填充。登录时可选择“记住密码”，已有账号可在“设置 → 管理账号”开启并重新验证。开启后仅在本机解锁时可访问保存的密码。会话刷新失效时，应用会在前台尝试重新登录一次。可在“管理账号”重试登录或忘记密码。若服务要求验证，按系统认证页的提示完成。第三方服务的接口和验证策略可能变化。

### 生成未签名 IPA

在装有 Xcode 26 或更新版本、iOS SDK 和 Metal Toolchain 的 Mac 上，从工程根目录运行以下命令。无需 Apple 开发者证书或 GitHub 令牌。

```sh
bash Scripts/build-ipa.sh
```

本机构建的输出在 `build/Unsigned/`。在该目录执行 `shasum -a 256 -c PikPak-unsigned.ipa.sha256` 检查文件完整性。本机构建默认不含应用凭据，可在 App 内填写个人凭据。

### 从 GitHub Releases 下载

在 [Releases](https://github.com/Bengerthelorf/pikpak-ios/releases/latest) 下载 `PikPak-iOS-版本号-arm64-unsigned.ipa` 和 `SHA256SUMS`。把两个文件放在同一目录，执行 `shasum -a 256 -c SHA256SUMS`。发布版包含 TMDB、弹弹play、31 个本机影片来源、Gfriends 和三份 JSON 规则。

这是面向 iPhone 和 iPad 的 Release 包，包含主应用、小组件、分享和「文件」扩展。重签时请为各目标使用匹配的标识符、授权和描述文件。共享容器、钥匙串和「文件」访问的授权见下方说明。

### 发布新版本

1. 在仓库的 **Settings → Secrets and variables → Actions** 设置 `TMDB_API_READ_TOKEN`、`DANDANPLAY_APP_ID` 和 `DANDANPLAY_APP_SECRET`。**任何下载公开 IPA 的人均可提取这三项凭据。** 只使用允许公开分发的应用凭据。更新 Secret 后需要重新构建，已下载的版本仍保留旧值。
2. 用 **Actions → Check provider credentials** 检查 TMDB 配置、弹弹play 签名搜索和弹幕下载。测试使用公开的示例剧名，日志不输出凭据或弹幕内容。
3. 在 [Config/Base.xcconfig](Config/Base.xcconfig) 更新版本号和构建号，发布说明放在 `Docs/Releases/版本号.md`。推送对应的 `v主版本.次版本.修订号` 标签，或在 **Actions → Unsigned iOS IPA → Run workflow** 选 `main` 并勾选 `publish`。脚本在 macOS 上构建，核对最终包后将 IPA 和 SHA256SUMS 直接发到 GitHub Releases。普通分支推送不触发发版。
4. 仅测试构建时，在 `main` 上取消勾选 `publish`。此时跳过应用凭据注入，构建产物在 Actions 保留七天。两种可选的 macOS 构建机均生成真机 arm64 程序。

发布版可在工程根目录用 `python3 Scripts/verify-ipa.py --catalog --tmdb --dandanplay /path/to/app.ipa` 检查架构、扩展、签名状态、来源和内置凭据。凭据只写入主应用资源，源码和个人备份中不包含应用内置值。

登录后进入「设置 → 影视库目录 → 资料来源」。发布版优先使用内置 TMDB，未内置的版本可填写个人凭据。关闭「启用 TMDB」可以停止请求。「设置 → 播放器 → 弹幕服务」中的弹弹play 与 Android 版一样优先使用包内凭据，源码构建未内置时可以手动填写。配置兼容服务地址后，应用只向所选服务查询，不转发官方凭据。

### 原生试用与 Xcode 画布

选 **PikPak Sample** 方案并按 **⌘R**，直接进入影视库。可在方案的 Run → Arguments 里把 `-sample-start=library` 改为 `-sample-start=secondSeason`，直接打开《北纬六十度》第二季。保留 `-sample-workspace`。这两个启动参数只在 Debug 构建中生效。

在 Xcode 打开 [XcodePreviews.swift](PikPak/App/XcodePreviews.swift)，选 iOS 26 或更新的模拟器运行时，打开 Editor → Canvas。九个 SwiftUI 画布入口分别展示云盘、影视库、第一季、第二季、深色、辅助功能字号、传输、离线库和设置。点击 Live 后即可切换标签与选择剧季。详见[原生控件与预览](Docs/NativeUI.md)。

只复核系统控件时，在 Mac 工程根目录执行 `bash Scripts/test-ios.sh --visual`。脚本在模拟器上选跑十个原生界面测试，完整通过时可检查十四张截图。使用 `DEVICE_FAMILY=iPad bash Scripts/test-ios.sh --visual` 可切换到 iPad。测试结果和附件位于 `build/Acceptance/` 下的时间戳目录里。

要对照系统动画，在 Mac 上运行 `bash Scripts/test-ios.sh --motion`。它会用全新模拟器录制两项示例测试，输出 `PikPak.mov`、Xcode 结果包和系统版本信息。已有模拟器不会参与录制。详见[录屏与复核](Docs/NativeUI.md#录制系统动画)。

### 扩展的签名配置

| 功能 | 配置 |
| --- | --- |
| 分享到 PikPak、继续观看和常用文件夹小组件 | 主应用、PikPakWidget、PikPakShare 使用同一 App Group `group.$(BASE_BUNDLE_ID)`。配置 `APP_ENTITLEMENTS = Config/Groups.entitlements`。 |
| 在“文件”中只读浏览 | 额外创建 `group.$(BASE_BUNDLE_ID).files`，仅分给主应用和 PikPakFiles。在这两个目标上启用 Keychain Sharing，使用 `$(AppIdentifierPrefix)$(BASE_BUNDLE_ID).files-access`。按示例启用 `MAIN_ENTITLEMENTS` 和 `PROVIDER_ENTITLEMENTS`。 |
| 实时活动和传输提醒 | 在“设置 → 下载与储存空间”分别控制传输和索引实时活动。索引默认开启，灵动岛和锁定屏幕只显示项数和用时。系统须允许实时活动，且 Widget 扩展应正常签名。后台更新由系统调度。 |
| 文件夹、相簿备份和追更 | 后台模式及任务标识已写入 Info.plist。iOS 自行决定调度时间，首次测试建议先手动运行。 |

按住应用图标可直接打开云盘、最近打开或新建云下载。小组件内容需授权。按住云盘文件夹可选择“添加到小组件”，最多选择四个。开启应用锁后不再向小组件提供个人内容，已显示内容的刷新时间由 WidgetKit 控制。

“文件”中只读显示未隐藏的目录及不超过 32 MiB 的文件。发布需用户在“设置 → 系统文件访问”中确认，并在“文件”App 的浏览位置中启用。授权到期后打开主应用刷新。启用应用锁、切换账号或退出登录时撤销访问。已被其他 App 保存的副本仍然存在。

### 本机资料来源

GitHub 的 IPA 工作流自动编入 Go 来源。直接打开 Xcode 工程时，可独立使用个人 TMDB 凭据、远端资料服务和本地 JSON 规则。要在本机编入 Go 来源，请准备 Go 1.27.4 或更高版本和完整 Xcode，在工程根目录执行以下命令后重新打开工程。

```sh
python3 OptionalProviders/prepare.py
```

脚本验证锁定的模块，构建 iOS 和模拟器静态库，并写入本机的 `Config/Providers.xcconfig` 和相关许可。只打包真机时可加 `--device-only`。宿主机验证可用 `python3 OptionalProviders/prepare.py --host-test`。已缓存依赖时可以追加 `--offline`。

登录后在“设置 → 影视库目录 → 资料来源”打开“启用成人影片资料”，进入“本机 MetaTube”授权所需站点或 Gfriends。返回上一页点“保存”，再到对应的影视库目录添加“本机 MetaTube”并调整查询顺序。站点均需单独授权，应用运行中不会下载或执行新的来源代码。

## 用示例空间体验

- 在“云盘”打开最近观看的《北纬六十度》，快进、添加书签或设置 A–B 循环。进入播放队列可以直接切到第 3 集。关闭后，示例进度会保留在本次会话。
- 在“影视库”切换海报和列表、切换剧季和片源、新建合集、预览前 12 秒。切换季后“播放”和“预览”均跟随新选择。从作品下方点演职员姓名，可以找到他在库里的其他作品。点右上角铅笔可手填片名、类型和简介，也可恢复原有资料。可在“设置 → 播放器”调整字幕和弹幕。
- 在影视库点“继续观看”查看按作品整理的续播进度。每张卡片标明剧季和集数，菜单支持从头播放、标记看完、移除记录。云盘的“最近打开”仍按文件显示。
- 在“传输 → 云下载”新建任务，填入示例链接，预览再创建，完成后查看所在目录。也可从云盘的加号打开示例分享，选择文件后转存。
- 在“设置 → 分析云盘空间”切换统计方式、查看活动、查找重复文件。搜索“补帧”可以直接打开本机画面处理。搜索“4K”可以调整默认片源画质。还可以从示例播放器的“本机画面处理”按片源分辨率记住输出尺寸。
- 在“设置 → 下载与储存空间”更改限速或移除示例离线文件。在“同步”选择某一类设置并备份，修改后可选择性恢复。在“追更提醒”关注示例分享后，前往分享中心核对。样例修改只保存在内存中。

Xcode 版无需登录也可以体验系统播放界面。在“设置 → 播放器”点“播放测试片段”，内置的 30 秒无声视频会用真正的 AVPlayer 播放。点右上角菜单选择“使用扩展控制”或“使用系统控制”。默认自动选择，在启用本机画面处理时使用扩展控制。两者共享同一个播放器。“本机工具”允许从系统“文件”选择本机视频，或计算 GCID 核对本地副本。这些操作不会上传文件。

测试视频由 [Swift 程序](Scripts/Fixtures/Lake.swift) 原创生成，项目中已包含编码后的 [Lake.mp4](PikPak/Resources/Lake.mp4)，不含音乐。应用和常规测试不需要 FFmpeg。[重新生成片段](Scripts/Fixtures/make-lake.sh)时需要本机有支持 libx264 的 FFmpeg，重新编码可能改变文件大小及 GCID。更新片段后需一并更新示例文件信息、工程校验脚本和对应的测试期望值。

Codex Cloud 预览使用官方 SwiftUI 子集和 WebAssembly，输入是主应用的 [PikPak](PikPak) 源目录。预览工具跳过 Xcode 配置、外部依赖、资源目录和扩展目标，使用 Swift 绘制示例封面并在本机演示数据流。预览中的“播放”演示时间轴和控制操作。登录、真实网络与文件、AVPlayer 解码、Metal、系统扩展、后台执行及签名安装需要原生环境。预览链接按会话授权，未写入源码。选择 **Reload app** 可以重置示例数据。

## 账号与数据

- 目录、文件、播放和分享操作会作用于当前账号。有效的系统验证页和对应的回调标识均由登录请求产生，应用不会从通用链接读取验证令牌。真实账号建议先用专门的测试文件夹验证。示例空间与真实账号隔离。
- “同步”备份所选资料与偏好。“文件夹备份”将所选文件夹或相簿中的本机原件上传到云盘。两者的授权相互独立。文件夹授权、相簿选择、设备通知和系统扩展开关不会随备份传播。
- “云盘 → 添加 → 上传照片或视频”使用系统照片选择器，只读取你选中的项目。定时相簿备份另行申请照片权限。选择自己创建的相簿和云盘目标并确认开启后，原始照片、视频和实况照片配对视频将分开上传，可能带有拍摄地点和编辑前的内容。只保存在 iCloud 的原件会推迟，重名或太大的文件会跳过。变更来源或目标后须重新开启。
- iOS 同步写入独立的 `.pikpak-ios`。可从换机入口读取 `.pikpak-droid` 的 v1 备份，先预览差异再合并，保留 Android 端原件。播放进度通过 PikPak 服务同步。
- “服务地址与令牌”默认不选，在 iOS 版中仅允许写入加密备份。已有的 Android 明文备份可能包含可直接读取的令牌。请妥善保管同步密码，遗忘后无法找回。
- “同步 → 清理云端备份”先检查当前账号的 iOS 目录和版本，确认后再核对并移到回收站。它会断开这台设备的自动同步并移除本地备份密钥，保留设备资料和 Android 目录。

## 验证

在 Mac 上可通过 [Scripts/test-ios.sh](Scripts/test-ios.sh) 依次检查工程、运行核心测试和界面测试，并编译未签名的真机 Release。

```sh
bash Scripts/test-ios.sh
DEVICE_FAMILY=iPad bash Scripts/test-ios.sh
```

也可单独运行 `python3 Scripts/verify-project.py` 和 `swift test`。Linux 核心测试需要 Swift 6、OpenSSL、zlib 与 SQLite 开发头文件和 pkg-config。详见[验证清单](Docs/Validation.md)，云预览通过无法证明 Xcode 签名构建、真实服务或 GPU 路径已通过。

本项目采用 [Apache-2.0](LICENSE)。各组件的来源、修改和版权见 [NOTICE](NOTICE)。PikPak 及其他服务名称归各自权利人所有。
