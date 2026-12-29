# 从 PikPak-Droid 到 iPhone 和 iPad

对照版本为 [PikPak-Droid 0.1.16](https://github.com/Bengerthelorf/pikpak-droid/tree/7f081a9) 和 [pikpaktui](https://github.com/Bengerthelorf/pikpaktui/tree/c0bd635)。这份表描述代码实现范围。真机签名、外部服务和各种设备能力需按[验收清单](Validation.md)单独检验。

## 导航与交互

沿用 DanXi-swift 按顶层目的地拆分导航的做法，把 Android 抽屉里的入口按用户正在做的事归类。参照 macIconChanger 的组织方式，将系统服务和视图分开。每个账号有独立的工作区、索引、播放状态、离线目录和任务队列。

| 位置 | 常用操作 | iOS 设计取舍 |
| --- | --- | --- |
| 云盘 | 最近打开、目录、搜索、上传、新建、分享 | 大标题下保留最近打开的横向列表。文件占据主内容区。工具栏放搜索、新建和更多，按住文件打开上下文菜单。iPad 宽屏使用目录侧边栏，折叠时保留当前位置。 |
| 影视库 | 作品、最近观看、分类、合集、配对、选季和选片源 | 海报用自适应网格，也可用系统列表查看进度。作品详情中优先放继续播放、简介和分集。少量剧季用分段控件，剧季多或开启辅助功能大字体时用菜单。 |
| 传输 | 本机传输、云下载、离线库 | 本机任务按状态分区，可在详情中查看速度和剩余时间，暂停、重试、调整队列或打开完成的文件。长按或左右轻扫可导出和移除。离线库按路径浏览并可整目录导出。 |
| 设置 | 账号、浏览、服务、播放、储存、同步、隐私 | 采用系统表单、开关、分组说明和搜索。[搜索索引](../PikPak/Kit/SettingsLookup.swift)支持多关键词、常用繁体写法和英语别名，可直达画面处理、手势、额度或空间分析。会改变授权范围、覆盖资料或永久删除的操作单独确认。 |

布局依据 Apple 的 [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars)、[Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars)、[Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) 和 [Materials](https://developer.apple.com/design/human-interface-guidelines/materials)。iOS 26 由系统绘制导航栏、标签栏和工具栏的 Liquid Glass。悬浮播放控制与短时反馈使用 [glassEffect](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)，迷你播放器使用系统标签栏附件。iOS 18 使用系统材质与安全区。文件行、正文、海报和表单保留清晰的内容层级。

## 功能对照

| Droid 工作流 | iOS 入口及实现 | 边界 |
| --- | --- | --- |
| 账号与登录 | [Accounts](../PikPak/App/Accounts.swift)、[Session](../PikPak/Kit/Session.swift) 支持会话刷新、多账号、可选的钥匙串记住密码、过期后重登、系统安全验证及切换账号时的任务隔离。 | 登录验证依赖服务和回调。预览无须输入密码。 |
| 目录与索引 | [Drive](../PikPak/Drive) 提供分层返回、根目录跳转、标签页、图标或列表、排序、分组、文件夹封面、全盘或目录搜索、保存条件和定位。支持树形图、空间分析、活动热力图、按日期查看新增数量、七日统计和重复文件筛选。 | 首页可选择显示已用量、剩余额度、每日流量、上传下载和离线额度。全盘分析和自动封面依赖已建立的索引。统计时应留意缓存时间和扫描范围。 |
| 文件整理 | 新建文件夹、收藏、标色、封面、备注、标签、重命名、批量复制移动、回收站和恢复。iPad 可在应用内拖放移动。可恢复操作由 [OperationJournal](../PikPak/Kit/OperationJournal.swift) 记录。 | 撤销会先核对远端状态。永久删除、分享、拷贝及已导出到其他 App 的副本不保证能撤销。 |
| 文件浏览与压缩 | [FilePreview](../PikPak/Drive/FilePreview.swift) 使用 Quick Look 和系统共享。云端压缩包浏览、本地 ZIP 选取解压、BitTorrent v1 文件树预览。 | 受支持的文件格式、ZIP 压缩方法与大小受系统及解析器限制。云端解压取决于账号权限。 |
| 本机工具 | [本机视频](../PikPak/Playback/LocalTrial.swift) 用单独会话播放 MP4、MOV 或 M4V。[文件标识](../PikPak/Settings/DeviceTools.swift) 支持计算、核对和拷贝 GCID。 | 不向账号同步本机视频。其他容器的支持取决于系统和片源。GCID 用于识别文件，不提供来源证明。 |
| 分享 | [ShareCenter](../PikPak/Drive/ShareCenter.swift) 管理有时限或带提取码的分享。接收分享时可逐层浏览、预览、选择、转存与关注。 | 分享失效、次数限制或需要额外额度时，由服务决定可用性。 |
| 上传与下载 | [TransferQueue](../PikPak/Kit/TransferQueue.swift) 配合[照片选择器](../PikPak/Transfer/PhotoUploadPicker.swift)实现持久队列和文件夹遍历，支持哈希秒传、分片上传、暂停重试、优先下载、空间检查、限速、校验与按路径离线保存。支持多链接云下载和任务管理。 | 普通下载用后台 URLSession，限速时使用前台分段请求。中断的上传保留本机暂存源，重试前应先核对远端，不保证续用上一次分片会话。 |
| 影视库 | [Library](../PikPak/Library) 处理扫描、过滤、排序、索引跳转、合集、版本、纠正配对、海报、剧照、演员、剧季和多片源。可按演员与多种类型交叉筛选，按评分等字段切换升降序，以年份、添加月份、演员或类型分组并随机预览。 | 发布版内置 TMDB，可在设置中关闭。TMDB 的海报与详情主图可以分别选择。地区分级、主创和代表作品视服务返回内容而定，查看全部分集和载入分集剧照时才查询对应资料。可单独调整资料查询并发数和来源顺序。受限类别须明确启用。手动指定和自动配对的来源可分别设置。 |
| 本地影视资料 | [编辑器](../PikPak/Library/PersonalEditor.swift) 支持片名、年份、分类、演员、类型与简介。修改整部作品时保留原先的版本关系和资料配对，可恢复。Android 备份中的手填资料和上一次识别结果可随影视库导入。 | 不修改云端文件名。开启影视库同步后，这些字段随影视库同步。手填片名不用于自动搜索外部资料或弹幕。已明确绑定的弹幕仍可按标识载入。 |
| 继续观看 | [续播规则](../PikPak/Kit/Continuing.swift)按作品保留最近一条可续播记录，保留实际文件版本。详情页的播放按钮、分集行、全部分集和连播优先使用手动指定的有效版本。未指定时优先选择有有效进度的最近版本。影视库与小组件按作品合并，云盘保留文件历史。 | 沿用 Android 的起止阈值。前三秒和最后十秒不续播。在最后五秒或片长最后 5% 中更短的时间范围才计为看完。未知时长保留有效进度。 |
| 资料来源 | [MetadataServices](../PikPak/Kit/MetadataServices.swift) 支持 TMDB、MetaTube、ThePornDB、自定义 JSON 抓取规则。发布版静态链接 [31 个 Go 影片来源和 Gfriends](../OptionalProviders/README.md)。 | 默认工程不含编译后的 Go 库。解析第三方返回的文档只用于取得资料。服务可用性与各自许可由提供者决定。 |
| 播放与续播 | [PlayerSession](../PikPak/Playback/PlayerSession.swift) 使用 AVPlayer，支持原画与转码回退、自动连播、队列、倍速、进度、A–B 循环、书签、片头片尾、网速、定时暂停和离线优先。可撤销跳过或取消下一集倒计时。拖动进度条时上移手指可精细调整，双指缩放最多三倍，横竖屏切换由当前窗口处理。支持画中画、AirPlay、锁屏控制、外部播放器确认和可选本机缓存。 | AVFoundation 支持的封装与编码因设备而异。遇到不兼容的原画时可选转码或经过确认的外部播放器。按需缓存只处理能够验证身份的渐进式资源。 |
| 系统控制与预览片段 | [AVKit](../PikPak/Playback/SystemVideo.swift) 处理默认视频控制。可选扩展控制以使用手势与本机处理。影视库提供[静音预览](../PikPak/Library/LibraryClip.swift)，跟随所选季、集和版本。 | 预览优先使用已下载的副本。远端流只读取渐进式文件，最长 12 秒，读取预算为 8 MiB，最多 5 次范围请求，包含重定向。20 秒后结束本次等待。无可用预览时仍可尝试正片。 |
| 字幕和弹幕 | 选音轨、内嵌字幕、两路外挂字幕、独立延迟和编码、首选语言、弹幕 XML、弹弹play 和兼容端点、按季绑定、屏蔽词和显示范围。 | 发布版内置弹弹play，自动请求默认关闭。只查询已识别且允许查询的作品。系统画中画与 AirPlay 不保证传递自绘字幕或弹幕。 |
| 视频增强 | [MetalGraph](../PikPak/Playback/MetalGraph.swift) 与 [VideoKernels](../PikPak/Playback/VideoKernels.metal) 用 MuLUT 或 Anime4K 处理画面，可分别控制输出分辨率和运动插帧。支持按片源短边记忆目标尺寸和跳过处理，自定义输出短边上限 2160、长边上限 4096 像素。持续丢帧时会暂时停止补帧，运行稳定后才会恢复。可截图和导出片段。在“播放信息”中可打开片源与统计叠加，查看编码、缓冲、丢帧与 Metal 提交帧率。 | HDR、受保护内容、外接输出、设备资源、发热和刷新率会限制处理。最终效果、帧率和耗电需在设备上测量。 |
| 同步与换机 | [SyncManager](../PikPak/Settings/SyncManager.swift) 支持分项、自动、手动、加密、差异和冲突处理。播放进度通过 PikPak 保存。Android v1 个人数据可按范围预览并导入。 | iOS 自用备份和 Android 备份分目录。导入是单向操作，未能对应的记录会计数。设备文件授权、通知权限和本机安全选项不会由恢复自动授予。 |
| 系统集成 | [Widget](../Widget)、[ShareExtension](../ShareExtension) 和 [FileProvider](../FileProvider) 分别承接桌面续播、常用文件夹、索引与传输实时活动、接收分享、“文件”中的只读浏览。长按应用图标可打开云盘、继续观看或新建云下载。 | 常用文件夹最多四个，仅向小组件提供所选名称、随机入口和账号作用域。共享容器与钥匙串需要配置签名。文件提供器用独立授权，仅列出符合条件的项目，单个文件上限 32 MiB，授权期一小时。 |
| 文件夹备份与更新提醒 | 由用户选择来源和云端位置，支持网络、电源与时间条件。可监测资料库目录和已关注分享的新增内容。 | iOS 决定后台执行时机。自动备份检查所选文件夹顶层或通过 [PhotoKit](../PikPak/Transfer/AlbumReader.swift) 读取指定相簿原件。每次最多处理 1,000 项、1 GiB 和上传 10 项，跳过隐藏、重名或大于 256 MiB 的文件。图库权限受限时部分相簿不可见。手工上传支持递归。 |
| 语言、隐私与更新 | 简体中文、繁体中文、英语、浅色深色跟随系统、应用锁、切换器遮挡。 | Android APK 安装器、三星 One UI 调色板与下载执行新版核心属于 Android 机制。iOS 版用系统外观、编译期链接和正常的 Xcode 或已签名应用更新流程。 |

## 预览和原生目标

- [PikPakApp.swift](../PikPak/App/PikPakApp.swift) 是主应用入口。预览和 Xcode 主目标共用 [PikPak](../PikPak) 里的 Swift 源码。小组件、分享扩展、文件提供器和 XCUITest 是独立 Xcode 目标。
- 云端编译使用官方 SwiftUI 子集。示例空间中的海报、任务、文件、播放进度和在线服务响应在 Swift 中生成，不调用真实账号。选择 Reload app 会清除本次交互状态。
- 正式目标通过 iOS 平台条件接入 AVFoundation、Metal、钥匙串、文件、系统分享和后台能力。完整测试路径见[验收清单](Validation.md)。在云端点过按钮无法确认这些系统能力或服务授权是否可用。
