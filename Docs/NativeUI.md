# 系统控件与云端预览

## 怎样判断界面是否原生

正式应用的界面入口为 [PikPakApp](../PikPak/App/PikPakApp.swift)。Xcode 使用 iOS SDK 提供的 SwiftUI、UIKit 和 AVKit。在 iOS 26 及以上系统上，请用包含 iOS 26 SDK 或更新 SDK 的 Xcode 重新构建。工程没有打开 [UIDesignRequiresCompatibility](https://developer.apple.com/documentation/bundleresources/information-property-list/uidesignrequirescompatibility)，也没有重绘标签栏、选中背景或分段控件。

| 操作 | 工程里的原生组件 | 可复核的细节 |
| --- | --- | --- |
| 选择云盘、影视库、传输或设置 | [TabView 和 Tab](../PikPak/App/PikPakApp.swift) | 以同一个 `Area` 绑定驱动内容和选中项。颜色、选中指示、滚动收缩与切换动画由系统管理。宽屏下系统可将标签栏放在顶部。 |
| 在目录间切换 | [NavigationStack、NavigationSplitView](../PikPak/Drive/FolderTabs.swift) | 文件夹路径绑定在工作区，iPad 宽屏采用系统侧边栏。保留系统返回、返回手势和标题菜单。 |
| 海报进入作品 | [NavigationLink](../PikPak/Library/LibraryPage.swift) | 使用系统缩放转场。开启“减弱动态效果”时使用默认导航转场。 |
| 选季、选集、换片源 | [Picker、List、Section、Button、Menu](../PikPak/Library/LibrarySelection.swift) | 两到四季采用分段选择。季数更多或辅助功能大字体改用菜单。每集的行内容包含标题、画质或进度，列表负责行布局和分隔线。切换季后播放入口跟随所选季。窗口较宽时，把封面放在片名和播放操作左侧。辅助功能字号下恢复上下排列。 |
| 切换本机、云下载、离线库 | [Picker](../PikPak/Transfer/TransferPage.swift) | 三个相关视图共用一个分段选择器，本机队列按传输状态分区，右侧的信息按钮打开系统表单。iOS 26 使用 `safeAreaBar`，辅助功能大字体下使用菜单。 |
| 手填影视资料 | [Form、LabeledContent 和原生表单输入](../PikPak/Library/PersonalEditor.swift) | 从作品工具栏打开，支持取消、保存和恢复，恢复前有系统确认框。简体、繁体和英文均有对应标签。 |
| 搜索云盘、影视库或设置 | [SwiftUI searchable](../PikPak/Settings/SettingsPage.swift) | 搜索区域、键盘和取消操作由系统管理。预览中仅在子集不支持该入口时使用 SwiftUI 文本框。 |
| 文件图标和预览 | [SF Symbols](../PikPak/Drive/FileCell.swift)、[Quick Look](../PikPak/Drive/FilePreview.swift) | 文件和目录沿用系统符号。缩略图为文件内容。云端缺字时用 Swift 形状呈现文件夹和纸张。 |
| 云盘活动 | [Swift Charts 与 DatePicker](../PikPak/Drive/SpaceAnalysis.swift) | 文件占比用扇形图，最近 26 周用矩形标记。点图表或用系统日期选择器读出当天和截至当天的七日总数。预览保留按周浏览。 |
| 从相册上传 | [PhotosPicker](../PikPak/Transfer/PhotoUploadPicker.swift) | 单次选照片或视频由 iOS 完成。定时相簿备份额外使用 PhotoKit 和系统授权框，手动选取不会开启定时任务。 |
| 更改设置 | [Form](../PikPak/Settings/SettingsPage.swift) | 使用系统 Toggle、Picker、Slider、Stepper 和导航链接。外观使用 `preferredColorScheme`，语言交给系统的单独应用语言设置。 |
| 继续观看 | [卡片与列表](../PikPak/Library/RecentsShelf.swift)、[完整列表](../PikPak/Library/ContinuingList.swift) | 横向滚动使用 `scrollTargetBehavior(.viewAligned)`。辅助功能字号切换为纵向条目。列表可以左滑移除本机记录，也可标记看完。 |
| 大型影视库 | [List 和 Section](../PikPak/Library/LibraryNavigation.swift) | 按片名排序时可显示系统分区索引。较大辅助功能字号自动改为列表，海报也可手动切换成列表。 |
| 视频系统控制 | [AVPlayerViewController](../PikPak/Playback/SystemVideo.swift) | 自动模式优先显示系统的播放、拖动、倍速、字幕、全屏和画中画控制。应用负责片源、队列和设置菜单。双字幕和弹幕只占用不接收点按的内容叠加层。 |
| 播放与小窗 | [AVPlayer 和媒体控件](../PikPak/Playback)、[标签栏附件](../PikPak/Playback/PlayerAccessory.swift) | 扩展控制由 SwiftUI 组合，支持本机增强、亮度、缩放、弹幕、队列和时间点操作。精细拖动基于 UISlider。AirPlay 与画中画使用系统接口。 |
| 主要操作与悬浮面板 | [系统按钮样式](../PikPak/App/SystemControls.swift)、[材质](../PikPak/App/Presentation.swift) | 在新系统上使用 `glassProminent`、`glass` 和 `glassEffect`。iOS 18 使用对应的标准按钮和系统材质。 |

Apple 的 [Materials](https://developer.apple.com/design/human-interface-guidelines/materials)、[Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars)、[Segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls) 和 [Motion](https://developer.apple.com/design/human-interface-guidelines/motion) 是设计依据。导航和浮动操作可以使用 Liquid Glass。分集行、表单、正文、图表和封面保持内容层次。颜色与透明度会随背景、系统版本、外观、对比度和辅助功能而变化。

[全局强调色](../PikPak/Resources/Assets.xcassets/AccentColor.colorset/Contents.json)沿用 DanXi-swift 的做法，引用 UIKit 的 [systemBlue](https://developer.apple.com/documentation/uikit/uicolor/systemblue)。iOS 负责在不同外观和对比度之间解析颜色。预览不会读取 Xcode 资源目录。底栏的选中位置由 SwiftUI 的选择绑定决定，与强调色配置相互独立。

## 主屏幕图标

[AppIcon.icon](../PikPak/Resources/AppIcon.icon) 沿用 PikPak-Droid 的蓝色、文件夹和表情轮廓，参照 macIconChanger 的 [Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer) 工程分为两个矢量图层。图层不包含圆角遮罩、阴影位图或高光位图。系统负责裁剪和渲染。Xcode 26 根据同名的 Icon Composer 文件生成不同外观和适用于旧系统的图标，工程也保留供旧工具链读取的 1024 像素图标资源。

请在 Icon Composer 预览浅色、深色、透明和着色变体，再在模拟器主屏幕确认小尺寸下的轮廓与对比度。云端预览的查看器图标来自查看器本身。

## 云端能验证什么

Codex Cloud 用主应用同一份 Swift 文件生成 WebAssembly 预览。它实现了 SwiftUI 的一部分，未运行 Apple 的模拟器、系统合成器或 SF Symbols 字体。示例工作区使用内存，模型的文件编码、解码和持久存储代码在 Apple 目标与 SwiftPM 测试中编译。适合检查导航、状态、点按目标、不同尺寸、深浅外观和示例数据流。不能据此验收 iOS 26 的光学折射、字形、系统运动曲线、触觉反馈或真机性能。

在云端用仅含四个 `Tab` 和一个 `Picker` 的独立小程序可以复现选中标题已变蓝、相邻标签图标仍为蓝色的现象。预览的 `arch(wasm32)` 分支在选择或切换外观后重新发布当前标签的辅助功能值，触发一次图标重绘。它没有替换标签栏或延迟切换页面。Apple 构建不包含这段逻辑。

## 在 Xcode 快速对照

打开 [原生画布入口](../PikPak/App/XcodePreviews.swift) 使用 Xcode Canvas 或选择 [PikPak Sample](../PikPak.xcodeproj/xcshareddata/xcschemes/PikPak%20Sample.xcscheme) 方案运行模拟器。画布和方案使用主应用的 `MainTabs`、`LibraryPage` 和 `LibrarySelection`。切换季后可返回、选片源、换标签再回来。采用辅助功能字号时，选季使用系统菜单，以免长标签挤在一起。对比深浅色时请在相同设备尺寸和位置查看。

在 Sample 方案的 Run → Arguments 里保留 `-sample-workspace`。可替换 `-sample-start=` 后面的值。

| 参数值 | 启动时的画面 |
| --- | --- |
| `drive`、`library` | 云盘或影视库 |
| `firstSeason`、`secondSeason` | 《北纬六十度》的对应季，保留主标签栏 |
| `transfers`、`offline` | 传输的本机或离线库分区 |
| `settings` | 设置首页 |

独立示例入口不恢复钥匙串账号，不显示登录和账号切换入口，也不注册后台任务。只有 Debug 构建包含这些入口。常规方案仍保留欢迎页的“体验示例空间”和登录能力。Apple 的系统字体、控件材质、辅助功能和动画由所选系统运行时提供。

## 录制系统动画

GitHub 的 **Actions → Native iOS preview → Run workflow** 可以直接在 Apple 模拟器运行示例。选择 `visual` 获取原生测试的截图附件，或选 `motion` 录制切换标签和选季的过程。设备可选 iPhone 或 iPad。仅手动触发，不使用登录凭据。公开仓库的测试附件可被他人下载，请保持示例工作区与个人资料隔离。

选择 `launch` 或在 Mac 上运行 `bash Scripts/test-ios.sh --launch`，会在新建的空白模拟器内独立启动七次应用，从云盘、影视库、两季详情、传输、离线库和设置分别进入，检查进程并保存系统截图。这个模式不依赖 XCTest。每张图对应一次直接启动，不能单凭这些图片证明页面间切换、续播与返回手势正确。

[录屏脚本](../Scripts/record-motion.py)使用 Xcode 的 `simctl io recordVideo`，录制 iOS 模拟器中运行的应用。需要装有完整 Xcode 的 Mac、相应的模拟器运行时和 Python 3。要检查 Liquid Glass，SDK 和模拟器系统都要至少为 26。请在项目根目录运行。

```sh
bash Scripts/test-ios.sh --motion
DEVICE_FAMILY=iPad bash Scripts/test-ios.sh --motion
```

这两条命令可分开使用。脚本选用本机较新的对应设备模板，新建一个临时模拟器，编译成功后才开始录制。它仅运行两项带有 `-sample-workspace` 的界面测试，不使用已有的模拟器或 `DESTINATION` 参数。结束后移除此次创建的设备。出现异常退出时，可在 Xcode 的 Devices and Simulators 中核对日志里的临时设备名。

输出保存在本机 `build/Acceptance/` 下对应设备的时间戳目录。打开 `PikPak.mov` 可看动作，`PikPak.xcresult` 保留断言和截图，`environment.txt` 记录 SDK 和系统版本。片头与两段测试之间可能包含模拟器启动画面。脚本不会上传文件。

- 第一段先在云盘、影视库、传输和设置间切换，再从海报打开详情。检查图标、标题和系统选中指示是否始终对应，选第二季后切到离线库，再回到第二季。
- 第二段从第二季播放《初雪》，回到第一季后继续《极昼》。主要观察系统分段选择和播放面板的呈现与关闭。这里使用 SwiftUI 示例播放面板。检查 AVKit 真实播放控制请按下文第 6 项操作。

## 在 Apple 设备上复核

1. 在 iOS 26 模拟器运行 `PikPak` 方案，进入“体验示例空间”。点四个标签并在两项之间快速切换，核对选中图标、文字和当前页面。滚动有封面的区域，观察系统滚动边缘和导航栏。
2. 从“影视库”进入《北纬六十度》。选第二季，确认显示《初雪》，点击上方的播放按钮，确认文件名含 S02E01。切回第一季并选择《极昼》的 2160p 片源。打开播放器核对文件名含 4K。
3. 进入“传输”选择“离线库”，返回“影视库”，核对选季与导航位置。再进入“传输”，确认仍选中离线库。
4. 切换系统深浅色、减弱动态效果、降低透明度、增强对比度、辅助功能字体与 VoiceOver。检查标签语义、季选择、播放按钮及状态读出。用 iPad 分屏重复一次。
5. 用 `bash Scripts/test-ios.sh --visual` 选跑界面对照用例，或用 `bash Scripts/test-ios.sh` 运行全部 [XCUITest](../UITests/PikPakUITests.swift)。其中 `testTabSelectionAndSeasonSurviveRoundTrip` 检查系统选中语义，`testPrimaryPlayFollowsTheSelectedSeason` 检查实际打开的文件。运行后请在 Xcode 的测试报告附件中查看云盘、影视库、两季详情和离线库的五张原生截图。
6. 在“设置 → 播放器”点“播放测试片段”，在系统控制和扩展控制之间切换。界面测试还会生成两张播放控制截图。测试通过仍需目视确认材质和动画。
7. 检查设置标签与播放器设置的两张截图。脚本会把 Xcode 测试报告与导出的附件保留在 `build/Acceptance/` 下的时间戳目录。
8. 从作品详情的铅笔按钮打开“编辑本地资料”，确认第十张附件中可以区分片名、年份、分类、演员和类型。取消后应保留原来的资料和季数。
9. 在“传输 → 本机”打开《去往森林》的信息按钮，确认第十一张附件中能看清文件、状态与目录。播放后返回仍应停在本机分区。
10. 在设置顶部用系统搜索输入 MuLUT，打开“本机画面处理”。第十二张附件应只显示本机处理相关的设置，运动补帧可以直接操作。
11. 在影视库点“继续观看”。第十三张附件应显示《北纬六十度》的 S1 E2 与 16:50。在菜单中标记看完后，作品应从续播列表消失，云盘的最近打开仍保留该条记录。
12. 从独立示例第二季旋转到横屏。第十四张附件应显示片名与播放按钮，底栏不应挡住播放入口。直接播放，关闭后转回竖屏，确认选中第二季。

完整的后台传输、实机媒体和授权验收见[设备清单](Validation.md)。
