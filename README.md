# MiFiBar

专为中兴主流 5G 随身 Wi-Fi 打造的 macOS 与 Windows 原生状态栏 / 系统托盘管理小工具。

平时用浏览器进随身 Wi-Fi 后台查信号、看流量或收验证码很繁琐，而且原厂网页后台只允许单会话登录，第三方脚本一旦轮询登录就会把正在浏览的网页踢下线。MiFiBar 常驻在 macOS 顶部菜单栏或 Windows 右下角系统托盘，安装包约 4 至 5 MB：在 F50 Pro / V50 / U30 等主力机型上，日常查看与后台低频流量/信号同步全程仅走免登录只读接口（0 登录态占用，绝不踢掉网页后台），只有当你主动执行发删短信、切卡、设备改名或拉黑操作时，才会按需临时登录。

![MiFiBar macOS 与 Windows 双端界面总览](https://imagehost.886800.xyz/2026/12/01-%E5%8F%8C%E7%AB%AF%E6%80%BB%E8%A7%88-%E8%AE%BA%E5%9D%9B%E4%B8%8EX%E6%A8%AA%E5%9B%BE-acbf8c02.png)

## 兼容设备与系统要求

- **支持设备**：
  - **主力全功能支持（免登录只读 + 按需签名写操作）**：**中兴 F50 Pro**（`MU3356` / `MU3353`）、**中兴 U30 Pro**（`MU5358` / `MU5353` / `U5353`）、**中兴 V50**（`MU3351`）、**中兴 U30 / U30 Air / U20**（`MU5350`）、**中兴流量大师 M3**（`MU5352`）、**中兴 F50 标准版**（`MU300`）。
  - **按需读会话支持**：**中兴 F40 / U25S**（`MU3650` 5G RedCap，因固件限制需在设置页保存一次管理密码以读取状态，合上面板时自动停止登录轮询防踢掉网页后台）。
  - **通用兼容模式**：其他采用中兴 `/goform/` 协议栈的随身 Wi-Fi 默认开启安全只读监控，支持在设置页按需开启实验性写权限或一键复制递归脱敏适配快照。
- **系统要求**：
  - **macOS**：macOS 13.0 及以上，原生包含 Apple Silicon（`arm64`）与 Intel（`x86_64`）双架构。
  - **Windows**：支持 Windows 10 / 11 `x64`（Intel / AMD），以及 Windows 11 `ARM64`（通过系统内置 x64 转译运行，不支持 Windows 10 ARM64）。

## 主要功能

- **实时蜂窝与机身状态**：展示实时上下行速率、CPU 温度三色状态、自带电池机型（如 U30 / U30 Pro / M3 / U25S）电量与充电徽标、5G SA / 5G NSA / 4G LTE 制式频段、上下行调制方式，以及 `RSRP`、`SINR`、`RSRQ` 四档信号评级。针对 5G 待机省电态（RRC Idle）部分字段置空的硬件特性，内置了频点反算与同小区平滑处理。
- **本地防归零流量账本**：随身 Wi-Fi 断电重启后机身流量计数容易清零。MiFiBar 在本地按卡与卡槽体系独立建账（实体卡优先按 `ICCID` 摘要识别并支持无 `ICCID` 槽位平滑迁移，内置 eSIM 与双卡槽按命名空间隔离），支持按卡设置月套餐额度、每月清零日（默认 1 号）、手动校准用量，在电脑离线期间若检测到随身 Wi-Fi 断电重启导致可能漏记会自动给出轻量提醒并支持一键跳转校准，同时通过零点双采样与低频快照统计「今日合计 / 今日已用」与「本月合计 / 本月已用」，全程不修改路由器自身的流量配置。
- **短信收发、容量预警与批量清理**：自动过滤路由器草稿与未收全的长短信分片，智能提取收信中的验证码支持一键复制；提供存储空间两级预警，支持一键全部标为已读、删除最早 20 条或清空已读短信（自动保留未读）。长短信发送采用标准 UTF-16 编码，修复原厂网页端发送 Emoji 代理对错位的问题；自适应各机型线上卡槽参数，切到内置纯流量 eSIM 时会自动禁用发送按钮防止报错。
- **自适应多卡切换与接入设备管理**：自动识别双实体卡 + 内置 eSIM（F50 Pro）、单外置卡 + 三网 eSIM（V50）、双卡槽 `0/1`（U30 Air 等）及单卡机型（F50 标准版 / F40 自动隐藏切卡页）。支持在线设备备注改名与黑名单管理，并实时比对本机活跃网卡随机私有 MAC，防止误将当前电脑拉黑断网。
- **零权限网关自动识别与应用内更新**：默认对接原厂网关 `192.168.0.1`。如果你修改过随身 Wi-Fi 的局域网段（比如改成 `192.168.8.1`），连接 Wi-Fi 或 USB 后打开面板会自动从系统路由表识别并核验受支持的中兴随身 Wi-Fi 网关，无需申请系统定位权限。设置页内置检查更新与一键校验替换重启（默认仅手动检查稳定版，也可按需开启在每次启动应用时及每 24 小时静默自动检查，或开启接收预览版更新），同时支持登录时自动启动、脱离目标网络自动隐藏状态栏 / 托盘图标（隐藏期间重新打开应用即可唤醒面板）、浅色 / 深色 / 跟随系统外观与自定义强调色。

## 下载与安装

### macOS

1. 下载 `MiFiBar-macOS-universal.dmg` 安装包（稳定版可直接走 [CNB 最新稳定版](https://cnb.cool/xxooioo/MiFiBar/-/releases/latest) 或 [GitHub 最新稳定版](https://github.com/xxooioo/MiFiBar/releases/latest)，如需体验最新预发布版本可前往 [CNB 发行版列表](https://cnb.cool/xxooioo/MiFiBar/-/releases) 或 [GitHub Releases](https://github.com/xxooioo/MiFiBar/releases) 下载；页面同时提供 `.zip` 压缩包供应用内一键更新或手动解压使用）。
2. 双击打开 `.dmg` 镜像，在弹出的引导窗口中将左侧 `MiFiBar.app` 拖入右侧 `Applications`（应用程序）文件夹即可完成安装，随后推出磁盘镜像。
3. 由于免费开源版本未使用付费 Apple 开发者证书公证，首次打开会被系统拦截，任选以下一种方式放行即可：
   - **系统设置放行**：首次双击打开提示未打开或无法验证开发者时，先点击 **完成**；随后打开 **系统设置 > 隐私与安全性**，滑到底部点击 `MiFiBar` 旁的 **仍要打开**，验证密码或触控 ID 后即可正常启动。
   - **终端命令放行**：若提示文件已损坏，或希望直接移除下载隔离标记，在终端执行以下命令后再打开：

     ```bash
     xattr -cr /Applications/MiFiBar.app
     ```

### Windows

1. 下载 `MiFiBar-Windows-x64-setup.exe` 安装程序（稳定版可直接走 [CNB 最新稳定版](https://cnb.cool/xxooioo/MiFiBar/-/releases/latest) 或 [GitHub 最新稳定版](https://github.com/xxooioo/MiFiBar/releases/latest)，如需体验最新预发布版本可前往 [CNB 发行版列表](https://cnb.cool/xxooioo/MiFiBar/-/releases) 或 [GitHub Releases](https://github.com/xxooioo/MiFiBar/releases) 下载）。
2. 双击运行安装程序，无需管理员权限（默认安装至当前用户目录，也支持自定义安装路径），若首次打开弹出 Windows SmartScreen 提示，点击 **更多信息 > 仍要运行** 即可完成安装。

### 后台密码说明

在 F50 Pro / V50 / U30 / M3 / F50 等机型上，日常只读查看信号、速率、流量、设备列表与短信内容无需填写密码；需要使用发删短信、切卡或设备改名拉黑功能（或连接 F40 / U25S 读取状态）时，点击右上角齿轮进入设置页填写一次后台管理密码即可。密码仅保存在你本机的系统凭据库（macOS 登录钥匙串 / Windows 凭据管理器）中；macOS 覆盖升级新版本后，首次执行写操作若弹出钥匙串访问确认框，选择 **始终允许** 即可。

## 从源码构建

### macOS

macOS 端工程位于 `macos/` 目录，基于 Swift Package Manager 构建，无需安装体积庞大的完整 `Xcode.app`，只需安装 macOS Command Line Tools（需 Swift 6.0 / Command Line Tools 16 及以上版本）：

```bash
# 运行核心协议与流量账本单元测试
cd macos && swift test

# 编译并签名打包双架构通用应用（产物位于 macos/dist/MiFiBar.app）
cd macos && bash scripts/package_app.sh

# 生成定制高清背景的拖拽安装镜像（产物位于 macos/dist/MiFiBar.dmg）
cd macos && bash scripts/create_dmg.sh
```

### Windows

Windows 端工程位于 `windows/` 目录，基于 Rust（Tauri v2 + Win32 API）与 TypeScript（Vite）构建，需安装 Rust stable 工具链、Visual Studio C++ Build Tools、Node.js 22 及以上版本：

```bash
# 安装前端依赖并运行前端校验与构建
cd windows && npm ci && npm test && npm run build

# 运行核心协议、流量账本与宿主单元测试
cd windows && cargo test

# 打包 NSIS 安装程序
cd windows && npx tauri build --target x86_64-pc-windows-msvc --bundles nsis
```

## 免责声明与开源协议

本项目为个人独立开发的非官方开源工具，与中兴通讯（ZTE）无任何关联或背书关系。项目所有网络通信仅发生在你的电脑与局域网随身 Wi-Fi 网关之间（除非你在设置页手动点击检查更新或开启自动检查更新），不包含任何联网统计、遥测或第三方服务调用。

基于 [MIT License](LICENSE) 协议开源。

## 社区致谢

本项目认可并支持 [LINUX DO](https://linux.do/) 社区的开源分享精神，感谢社区为开发者提供技术交流与开源项目展示平台。
