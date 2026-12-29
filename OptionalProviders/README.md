# 可选的本地资料提供方

主应用、网络客户端和界面使用 Swift。GitHub 的 IPA 工作流使用本目录的 Go 桥接层把锁定版本的 MetaTube SDK 编入主应用，Swift 通过 `CMetaTube.h` 读取来源列表和结果。直接打开 Xcode 时可以按需配置本机来源。Codex Cloud 的示例预览不连接第三方站点。

## 构建

在工程根目录操作，准备 Python 3.10 或更高版本、Go 1.27.4 或更高版本、C 编译器和网络。脚本关闭隐式工具链下载，并验证依赖模块。首次运行需要 Go 模块源。已预热模块缓存时可以追加 `--offline`。

```sh
python3 OptionalProviders/prepare.py --host-test
swift test -Xswiftc -I -Xswiftc "$PWD/build/HostCatalog/include" -Xlinker -L"$PWD/build/HostCatalog"
```

宿主机测试只检查桥接、注册和数据转换。为 iOS 启用时，在装有 Xcode 的 Mac 上执行以下命令并重新打开工程。

```sh
python3 OptionalProviders/prepare.py
```

后者用临时目录构建 iOS arm64 和模拟器 arm64、x86_64 静态库，并生成 `build/iOSCatalog`、`Config/Providers.xcconfig` 以及 `PikPak/Resources/Licenses/metadata-go.txt`。发布含有该库的版本时一并保留许可。移走本地生成的 `Config/Providers.xcconfig` 并清理构建目录即可停用。重新构建或升级依赖时请复核上游许可与传输策略。

GitHub Actions 采用 `python3 OptionalProviders/prepare.py --device-only`，只构建 iPhoneOS arm64 静态库。打包后用 `python3 Scripts/verify-ipa.py --catalog build/Unsigned/PikPak-unsigned.ipa` 检查可执行文件中的 31 个影片来源、Gfriends、许可和三份 JSON 规则。含 TMDB 应用凭据的版本可追加 `--tmdb`，检查不会输出令牌。

## 数据处理

- 构建脚本在临时副本上调整网络传输、安全连接和超时，不修改 Go 的模块缓存。运行中的 App 不会动态安装代码。
- 只有用户配置的来源才应接收查询。查找影片会向第三方发送片名或编号，网络可用性和响应字段依赖上游。使用前请确认有权使用该来源。
- 修改 SDK 或桥接时应同时更新锁文件、许可、Swift 端 ID 对照和对应测试。iOS 工程使用本地库时仍需在模拟器和真机分别确认来源注册、TLS、超时和取消行为。
