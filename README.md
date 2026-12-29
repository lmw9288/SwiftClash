# SwiftClash

轻量、纯原生的 macOS Clash / **Mihomo** 客户端（Swift + SwiftUI + AppKit，零第三方 SwiftPM 依赖）。

## 特性

- **菜单栏优先（Menu-Bar First）**：点击菜单栏图标弹出原生 Popover，一步切换规则/全局/直连模式、系统代理、TUN、节点、测速、刷新订阅与复制终端代理命令；关闭主窗口自动隐藏 Dock 图标。
- **三层确定性配置管线**：
  1. 原始订阅 YAML 只读保存（保留注释、YAML 锚点 `&`、别名 `*`、merge key `<<:`，支持缩进及顶格 `- ` 列表）。
  2. 可视化「我的优先规则」自动插入 `rules:` 顶部，支持可选高级 YAML 覆写。
  3. App 运行时设置（端口、IPv6、局域网、本地随机空闲控制端口 + 每次启动随机 32 位 Secret、TUN/DNS）。
  - 每次重载前先执行 `mihomo -t` 预校验，失败绝不影响当前可用网络。
- **稳定系统集成**：
  - 系统代理带退出 / `SIGINT` / `SIGTERM` 同步清理与崩溃启动自动恢复。
  - 监听网络切换与休眠唤醒自动同步状态。
  - 免 $99 Apple 开发者账号的 TUN Helper（轻量 `LaunchDaemon`，首次开启时 Touch ID/密码授权）。
- **连接流右键加规则**：在实时连接列表中右键任意域名或进程，一键添加「始终代理 / 始终直连 / 拒绝」并热重载。

## 快速开始

### 1. 安装 Mihomo 内核（任选一种）
- 方式 A：运行脚本自动下载最新对应架构内核：
  ```bash
  ./scripts/download_mihomo.sh
  ```
- 方式 B：打开 App 后在「设置」中点击「从 GitHub 下载最新版」或选择本地 `mihomo` 二进制。
- 方式 C：把 `mihomo` 放到 `vendor/mihomo`，运行打包脚本时会自动内嵌进 `.app`。

### 2. 构建与运行
```bash
# 运行单元测试
swift test

# 打包 build/SwiftClash.app（含 ad-hoc 签名）
./scripts/build_app.sh

# 启动应用
open build/SwiftClash.app
```

## 目录结构

- `Sources/SwiftClashCore/` — 核心模型、三层 YAML 编译器、持久化存储、Mihomo HTTP/WS 客户端、进程/代理/TUN/网络监控管理器
- `Sources/SwiftClash/` — SwiftUI + AppKit 菜单栏与主窗口界面
- `Tests/SwiftClashCoreTests/` — 核心单元测试
- `scripts/` — `.app` 打包与 `mihomo` 下载脚本
