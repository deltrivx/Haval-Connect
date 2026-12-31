# 哈弗助手 0.3.0（Release 说明草稿）

> 状态：草稿。正式 Release 待 Mac 本地 Xcode 构建 IPA、真机自签验证后发布；发布时附 `Haval-Connect-unsigned.ipa` 与 `SHA256SUMS`。

哈弗助手是一款 iOS 原生 App，在局域网内连接并管理哈弗车机（Android 中控），替代电脑端 adb。非官方项目，与长城汽车、哈弗品牌无隶属关系；基于 [ADBClient-iOS](https://github.com/lionlggnd/ADBClient-iOS)（GPL-3.0）二次开发。

## 本版内容

- **设备主页**：mDNS 自动发现、手动 IP:5555 连接、最近设备、回前台自动重连；车机只读状态（uid / 无线 ADB 端口 / 全屏策略 / 安装过滤）；明文连接风险提示
- **应用管理**：筛选、搜索、启停/禁用/卸载/清数据/清缓存/提取 APK、权限管理，高危操作二次确认
- **安装**：在线安装（APK 直链仅 HTTPS；GitHub 仓库链接自动解析 Release/仓库内 APK）、下载进度与取消、SHA-256 与来源展示、未连接先下载；本地安装区分分包与独立多选；历史记录脱敏存储、去重、删除/清空；安装选项 `-d/-g/-t` 默认关
- **终端**：类 platform-tools 命令、交互 shell、快捷命令条、首次风险提示；安装任务期间锁定输入
- **工具箱**：全屏设置（仅导航栏）、文件管理、日志导出；一键解锁提供预检与备份，**执行默认禁用**（无线 root/remount 未真机验证，验证后启用）
- **品牌与工程**：Bundle ID `com.deltrivx.havalconnect`、简体中文界面、品牌红 accent、启动动画可跳过；CI 构建未签名 IPA 并附校验和；逻辑单元测试与本地化校验进 CI

## 安装

下载 `Haval-Connect-unsigned.ipa`，核对 SHA-256 与 `SHA256SUMS` 一致后，用 Sideloadly / AltStore / SideStore 以自己的 Apple ID 自签安装。iOS 16+，需开启开发者模式并信任证书；免费 Apple ID 7 天重签。

## 连接车机

手机与车机同一局域网（车机热点或同一 Wi-Fi），车机 ADB 监听 5555；在「设备」页点自动发现的车机或手动填 IP:5555，车机弹窗时允许调试。已验证样本：mek_8q / Android 9 / userdebug；其他车型未逐一验证。

## 安全提示

ADB TCP 5555 为未加密连接，只在可信网络使用；在线安装只装可信来源并核对 SHA-256；停车状态下操作。

## 已知限制

- 切后台断连（iOS 限制），回前台自动重连
- 一键解锁执行未启用；全屏恢复默认写法待真机验证
- 应用列表仅显示包名；不支持 USB、forward/reverse/sideload/backup
