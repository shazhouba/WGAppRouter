# WGAppRouter

面向 macOS 的原生 SwiftUI **WireGuard 按应用分流（Per-App Split Tunneling）** 工具，支持在单个 App（如 Google Chrome）内部继续**叠加按目标域名 / IP 分流**。

## 核心特性

- **零服务端改造**：直接导入标准 WireGuard `.conf` 配置文件（支持拖拽导入、文件选择或粘贴文本）。
- **macOS 原生 App 体验**：SwiftUI 菜单栏快捷面板 + 主管理窗口，自动扫描本机已安装/运行中的应用并展示原生图标，也支持 `curl` / `git` / `ssh` 等 CLI 进程。
- **双模式按 App 分流**：
  - **白名单模式**：默认直连，仅勾选的应用走 WireGuard；
  - **黑名单模式**：默认全局走 WireGuard，勾选排除直连的应用。
- **单 App 叠加目标域名 / IP 分流（专为 Chrome 优化）**：
  - 自动按 `.app` 安装包前缀匹配，覆盖 Chrome 的所有 Helper / Renderer 子进程；
  - 支持给 Chrome 单独设定默认流向（例如“默认直连，命中列表走 WireGuard”，或“默认走 WireGuard，命中列表直连”）；
  - 支持批量粘贴域名、`*.后缀`、URL、IP / CIDR 或 Clash 规则行，内置快捷预设模板；
  - 内置 **QUIC (UDP/443) 回落 TCP** 开关，解决个别站点 HTTP/3 域名嗅探不稳定问题；
  - 规则联动 DNS：走 WireGuard 的目标域名自动经隧道内 DNS 解析，兼顾企业内网解析与防 DNS 污染。
- **实时连接监控与一键加规则**：
  - 实时展示每个 App 发出的活跃连接、嗅探到的真实域名、命中策略（WireGuard / 直连）与实时上下行速率；
  - 右键任意活跃连接可一键将该域名或 IP 加入对应 App 的叠加分流规则。
- **预留多线路架构**：一期默认单主线路，底层数据模型与规则编译器已支持多条 WireGuard 隧道并存与独立指派。

## 快速使用

### 1. 运行已打包的 App

直接双击或运行：

```bash
open dist/WGAppRouter.app
```

也可直接拖入 `/Applications` 目录作为常规 Mac 软件使用。

### 2. 首次配置 3 步走

1. **安装后台特权服务**（仅需授权一次）：打开左侧 **「设置与日志」** → 点击 **「一键安装并启动后台服务」** 并输入系统密码。之后在菜单栏开关和热重载规则均免密秒开。
2. **导入 WireGuard 配置**：打开 **「WireGuard 隧道」** → 拖入或选择你的 `.conf` 配置文件。
3. **设置应用与 Chrome 叠加规则**：打开 **「应用分流」** → 添加应用并选择 `直连`、`全部走 WireGuard` 或 `自定义叠加分流…`；点击左侧底部 **「启动分流」** 后，可在 **「实时连接」** 中实时核验每一条流量去向。

### 3. 从源码重新打包

```bash
cd WGAppRouter
chmod +x Scripts/build_app.sh
./Scripts/build_app.sh
```

## 卸载与清理

在 App 内的 **「设置与日志」** 页面点击 **「彻底卸载后台服务」** 即可干净移除系统 `LaunchDaemon` 及 `/Library/Application Support/WGAppRouter` 运行目录，随后删除 `WGAppRouter.app` 即可。
