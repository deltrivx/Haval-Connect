# 哈弗助手（Haval-Connect）

一款 iOS 原生 App，在局域网内发现、连接并管理哈弗车机（Android 中控），替代电脑端 adb 完成日常操作：连接车机、管理应用、安装 APK、文件传输、终端，以及面向哈弗车机的工具箱（全屏设置、一键解锁检测等）。

> **非官方声明**：本项目为个人开源项目，与长城汽车、哈弗品牌无任何隶属或授权关系；「哈弗」及相关标识归其权利人所有。本仓库为哈弗助手的唯一官方仓库：源码、[Releases](https://github.com/deltrivx/Haval-Connect/releases) 与[问题反馈](https://github.com/deltrivx/Haval-Connect/issues) 都在这里，独立开发维护，不依赖其他仓库。修改记录见 [CHANGELOG](CHANGELOG.md)，软件方案见 [docs/方案.md](docs/方案.md)，开源许可与第三方声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

- 客户端：iPhone / iPad，SwiftUI，iOS 16.0+
- 交付：未签名 `.ipa`，用 Sideloadly / AltStore / SideStore 自签安装
- 连接：局域网直连车机 `adbd`，不依赖电脑、不依赖 adb server

## 功能

- **设备（主页）**：mDNS 自动发现（`_adb._tcp` / 无线调试服务）、手动 IP:端口连接、最近设备、回前台自动重连；显示型号、Android 版本、序列号、连接类型；哈弗只读信息（root 状态、`service.adb.tcp.port`、`policy_control`、安装过滤开关）；重启、开启 TCP 5555、断开。
- **应用**：显示应用程序名称、图标、版本（versionName）与 APK 大小（按需读取：默认只补全用户应用，其他分类切换/搜索时才补全；优先只取 Manifest/arsc/图标条目、3 路并行，缓存命中秒显，名称未读到时先显示包名）；用户/系统/已停用/已卸载筛选，名称与包名搜索；启动、强停、启用/禁用、卸载（含系统应用 user 0 卸载）、清数据、清缓存、恢复、提取 APK；详情与运行时权限授予/撤销。高危操作均二次确认。
- **安装**：
  - 在线安装：粘贴 APK 直链（仅 HTTPS）或 GitHub 仓库链接（自动解析 Release / 仓库内 APK 候选），下载带进度与取消，校验 ZIP 结构并展示 SHA-256 与来源域名后确认安装；未连接时可先下载。
  - 本地安装：从「文件」选择 APK，区分「分包一组」与「多个独立应用」两种模式。
  - 历史记录：自动记录、去重置顶、左滑删除、一键清空；链接脱敏后存于 App 沙盒，不联网同步。
  - 安装选项默认仅覆盖安装 `-r`；降级 `-d`、授予全部权限 `-g`、测试包 `-t` 默认关闭，开启有风险提示。
- **终端**：类 platform-tools 命令（connect/pair/shell/logcat/install/push/pull/reboot 等）、交互式 shell、命令历史、输出复制；底部快捷命令只显示中文名称（重新挂载读写、恢复只读挂载、挂载状态、设备型号、存储空间、重启等 20 条），点击自动填入执行。
- **工具箱**：远程输入（iPhone 键盘输入英文整段发送到车机输入框，见下方说明）、全屏设置（自选应用/全部应用/恢复默认，仅隐藏导航栏）、一键解锁（预检/备份/流程，见下方门控说明）、文件管理、操作日志导出、设置入口。
- **文件**：浏览车机文件系统，下载/上传/新建/重命名/删除，安装车机上已有 APK。
- **设置**：ADB 密钥名、公钥查看/复制、重新生成密钥；关于、版本与开源许可。
- 界面语言：简体中文 / English / Italiano，按系统语言自动选择。

### 远程输入说明

工具箱「远程输入」类似 Apple TV 用 iPhone 输入：车机上点好输入框，手机上打字整段发送，含粘贴剪贴板发送、空格/退格/回车/清空输入框。走 Android 原生 `input text` / `input keyevent` 通道，**仅支持英文、数字和符号**，无需在车机安装任何输入法，车机自带键盘不受影响；非英文字符会在发送前提示数量并在发送后明确告知忽略了多少，不会静默丢弃。车机不会像 Apple TV 那样自动在 iPhone 弹出键盘，需手动打开远程输入页。

### 一键解锁门控说明

一键解锁（root / disable-verity / remount / 持久化无线 ADB / 解除安装过滤）目前**默认禁用执行**：无线通道下 `root:`、`remount` 尚未在真机验证通过，App 内只提供只读预检与备份，按钮会说明原因。验证通过后才会启用。不要把「能检测」理解为「已解锁」。

## 车机连接引导

前提：车机已开启 ADB 并在局域网监听（已验证样本：`mek_8q` / Android 9 / userdebug，`service.adb.tcp.port=5555` 已持久化；其他车型/版本未逐一验证）。

1. 手机与车机处于同一局域网：连接车机热点，或两者连同一 Wi-Fi。车机 IP 可能变化（热点动态分配），以车机当前 IP 为准。
2. 打开哈弗助手「设备」页：自动发现列表里点车机即可连接；没发现时手动填车机 IP、端口 `5555` 点「连接」。
3. 首次连接车机屏幕可能弹出「允许 USB 调试」授权，点允许（可勾选始终允许）。
4. 连接成功后状态卡显示型号与 IP；回前台会自动尝试重连上次设备。

连不上时依次检查：手机/车机是否同网段、iOS「本地网络」权限是否允许本 App、车机 ADB 是否在监听 5555、IP 是否已变化、是否连了公共 Wi-Fi（隔离客户端会互不可达）。

## 安全风险（务必阅读）

- 经典 ADB TCP 5555 是**未加密**连接：同一局域网内他人也可能尝试连接车机。只在可信网络（车机热点/家庭 Wi-Fi）使用，不要在公共 Wi-Fi 下开启或使用。
- 本 App 能卸载应用、清数据、删文件、执行任意 shell 命令：误操作可能导致车机应用异常。操作前确认包名与路径，重要数据先备份。
- 在线安装的 APK 来自你粘贴的链接：只安装可信来源，核对确认页的来源域名与 SHA-256；`-g`（授予全部权限）与 `-d`（降级）非必要不要开。
- 停车状态下操作车机；行车中不要使用本 App。

## 安装（IPA 自签）

从本仓库 [Releases](https://github.com/deltrivx/Haval-Connect/releases) 下载 `Haval-Connect-unsigned.ipa`（及 `SHA256SUMS` 校验文件）。IPA 由维护者在本地 Mac 上构建后随 Release 发布，不使用 GitHub Actions。

IPA 未签名，用 Sideloadly / AltStore / SideStore 以自己的 Apple ID 签名安装；iOS 需开启开发者模式并信任证书；免费 Apple ID 签名 7 天过期，需重签。安装前建议核对 SHA-256 与 `SHA256SUMS` 一致。

## 构建

需要 macOS + Xcode、XcodeGen、CMake，构建时联网拉取锁定 commit 的 BoringSSL：

```bash
bash scripts/build-boringssl.sh   # BoringSSL 静态库（arm64，锁定 commit）
xcodegen generate                  # 生成 HavalConnect.xcodeproj
xcodebuild -project HavalConnect.xcodeproj -scheme HavalConnect \
  -configuration Release -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO build
```

构建前先跑本地校验：`python3 scripts/check-localization.py` 与 `bash scripts/run-logic-tests.sh`。打包未签名 IPA：把 `HavalConnect.app` 放进 `Payload/` 后 zip 为 `Haval-Connect-unsigned.ipa`，并生成 `SHA256SUMS`。发布流程：本地构建校验通过后，在 GitHub 建 Release（tag 如 `v0.3.1`），上传 IPA 与 SHA256SUMS；本仓库不使用 GitHub Actions workflow。

工程结构：

```
ADBClient/
  App/        入口与 Tab 结构
  Core/       ADB 协议（连接/流/sync）、mDNS、安装器、设备管理
  Features/   Device / Apps / Install / Terminal / Toolbox / Files / Settings / Splash
  Native/     C + BoringSSL（RSA、socket、TLS、SPAKE2 配对）
  Resources/  zh-Hans / it 本地化
  Shared/     通用视图与文件选择器
project.yml   XcodeGen 工程定义
scripts/      BoringSSL 构建、逻辑测试
docs/         软件方案、Release 说明
```

## 截图

（待真机截图补充：设备主页 / 安装 / 工具箱。仓库不放示意或伪造图片。）

## 已知限制

- iOS 切后台会挂起网络连接，ADB 连接会断；回前台自动重连，安装/下载中断会明确报错。
- 不支持 `forward`、`reverse`、`sideload`、`backup`、`bugreport`，不支持 USB 连接。
- 应用名称与图标靠读取车机 APK 解析（优先只取所需条目，失败回退整包拉取）：超大 APK（>300MB）或解析失败的应用只显示包名；首次读取按需进行，之后走本机缓存。
- 一键解锁执行未启用（见门控说明）；全屏「恢复默认」写法待真机验证。
- 仅在单一样本车机（mek_8q / Android 9）上验证过连接类功能，其他车型/版本请谨慎并反馈。

## FAQ

- **自动发现不到车机？** 确认同网段、本地网络权限已开；仍不行手动填 IP:5555。mDNS 在部分路由器/热点下会被隔离。
- **配对端口和连接端口搞混？** 无线调试配对用 6 位码的配对端口，配对成功后连接要用无线调试页显示的另一个端口；经典 TCP 直接用 5555，不需要配对。
- **在线安装提示不支持 http？** 出于安全仅支持 HTTPS 直链；把链接换成 https 或先下载到本地再本地安装。
- **GitHub 链接解析不到 APK？** 该仓库 Release 与文件树里都没有 `.apk`，或 API 限流（等提示的恢复时间）；也可直接粘贴 APK 直链。
- **安装失败 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`？** 签名与已装版本不一致，需先卸载旧版（注意数据）再装。
- **历史记录会上传吗？** 不会，只存本机沙盒且链接已去掉查询参数。

## 许可

[GPL-3.0](LICENSE)。第三方组件声明（BoringSSL，Apache-2.0 等）见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。Android 为 Google LLC 商标；本项目与 Google、长城汽车均无隶属关系。
