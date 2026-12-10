# AI 网关（macOS 版）

macOS 原生轻量桌面客户端（Swift + AppKit + WKWebView，Universal 通用二进制，同时支持 Apple Silicon M 芯片与 Intel Mac，系统要求 macOS 12.0+）。固定连接局域网多用户 AI 网关管理台 `http://192.168.102.12:8889`，内置一键配置本机 Codex 与防串号清理能力。

## 安装与首次打开放行

1. 从 GitHub Actions 的 **Artifacts**（或 Releases）下载 `AI-Gateway-macOS-Universal.dmg`。
2. 双击挂载 `.dmg`，将 **「AI 网关.app」** 拖入 **Applications（应用程序）** 文件夹。
3. 因无付费 Apple 开发者账号公证，首次打开若系统提示「无法验证开发者」或「已损坏」，在 Mac「终端」执行一次放行命令即可永久正常双击打开：

```bash
xattr -cr "/Applications/AI 网关.app"
```

## 核心功能

- **侧栏「本机 Codex」卡片**：登录进入管理台后，左侧栏左下角用户卡片正上方自动呈现同款圆角卡片，提供「一键配置 Codex」「检测冲突」「清理代理」（侧栏折叠时自动切换为单字竖排「配 / 检 / 清」）。
- **一键配置本机 Codex**：绕过旧系统代理直连网关：
  1. 请求 `GET /health` 解析实际代理主机和端口（`0.0.0.0` / `::` 自动替换为 `192.168.102.12`）。
  2. 下载并校验网关 CA，只读读取 macOS 系统受信任根证书（不弹密码框、不需要管理员权限），按 SHA-1 指纹去重合并，原子写出无 BOM UTF-8 + LF 的 `~/.codex/ai-count-tools-ca.crt` 与 `~/.codex/gateway-ca-bundle.pem`。
  3. 从 `WKHTTPCookieStore` 读取 `ai_gateway_session` Cookie，请求 `GET /api/codex/client-auth`，无损写入 `~/.codex/auth.json`（权限 `0600`；覆盖原生非托管文件前自动备份 `auth.json.bak`）。
  4. 备份原 `~/.codex/.env` 为 `.env.bak`，保留自定义行和注释，写入带 URL 编码账密的 `HTTP_PROXY` / `HTTPS_PROXY`、`NO_PROXY` 与 `SSL_CERT_FILE`（权限 `0600`，不用 `CODEX_` 前缀）。
  5. 执行只读代理 TCP 探测及 `~/.codex/config.toml` / Shell 环境变量冲突检查，提示完全关闭并重开 Codex 生效。
- **密码与防串号**：登录密码仅暂存在本次运行内存中，**绝不写入磁盘**；应用重启后靠 Cookie 免登且内存无密码时，弹出与 8889 风格一致的网页密码补输窗。退出登录或切换账号时自动清空内存密码，并清理 `~/.codex/.env` 受管代理键与网关托管态 `auth.json`（保留用户原生登录凭证）。
- **窗口与菜单栏**：点左上角红叉隐藏窗口到 macOS 顶部菜单栏不退出；点击顶部菜单栏图标选择「打开」或点击 Dock 图标均可恢复；菜单栏「退出」或 `Cmd+Q` 彻底结束进程。

## 构建（GitHub Actions 云端 Mac）

代码推送至 `main` 分支（或手动触发 Actions）后，`.github/workflows/build-macos.yml` 会在 `macos-latest` 自动执行无参数脚本 `Scripts/build-macos.sh`：

1. 核验所有 `.swift` 文件 <= 600 行与内嵌 JS 语法；
2. 编译并运行 `Tests/CodexConfigTests.swift` 离线单元测试（临时目录隔离，不触碰真实 `~/.codex`）；
3. 编译 `arm64` + `x86_64` Universal 通用二进制，组装 `AI 网关.app`（含 `AppIcon.icns` 与菜单栏图标）并打包产出 `dist/AI-Gateway-macOS-Universal.dmg` 与 `.zip`。
