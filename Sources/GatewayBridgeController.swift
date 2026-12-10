import Foundation
import WebKit

/// 说明：macOS WKWebView 桥接消息与 Codex 后台任务控制器类。
/// 作用：校验同源来源、维护内存账密与 Cookie 读取，并在后台线程编排一键配置、冲突检测与退出防串号清理。
final class GatewayBridgeController: NSObject, WKScriptMessageHandler {
    /// 说明：WKScriptMessageHandler 注册名称常量。
    /// 作用：与前端脚本 window.webkit.messageHandlers.gwDesktop 对应。
    static let handlerName = "gwDesktop"

    /// 说明：当前固定网关 URL 字符串。
    /// 作用：用于同源校验与后端请求基准地址。
    let gatewayURL: String
    /// 说明：当前网关 URL 的主机名（用于匹配 Cookie 域）。
    /// 作用：仅读取属于当前网关主机的 ai_gateway_session。
    private let gatewayHost: String
    /// 说明：当前网关的 scheme + host + port 源前缀。
    /// 作用：拦截非同源页面的脚本消息。
    private let gatewayOrigin: String
    /// 说明：绑定的 WKWebView 弱引用。
    /// 作用：用于读取 WKHTTPCookieStore 及回推页面状态和网页弹窗。
    private weak var webView: WKWebView?
    /// 说明：后台交互任务忙碌标记。
    /// 作用：防止并发执行一键配置或清理任务。
    private var busy = false
    /// 说明：仅保存在运行期内存中的当前登录用户名。
    /// 作用：写入代理 Basic 鉴权与切号检测。
    private var cachedUsername = ""
    /// 说明：仅保存在运行期内存中的当前登录密码（绝不落盘）。
    /// 作用：用于无感写入 .codex/.env 正向代理凭据。
    private var cachedPassword = ""
    /// 说明：等待网页密码补输弹窗提交期间暂存的网关会话 Cookie。
    /// 作用：避免向网页暴露 HttpOnly Cookie，提交或取消后立即清空。
    private var pendingSessionCookie = ""

    /// 说明：构造桥接控制器并解析固定网关地址分量。
    /// 作用：在绑定 WKWebView 前准备好同源校验基准。
    init(gatewayURL: String = kDefaultGatewayURL) {
        self.gatewayURL = gatewayURL
        let parsed = URL(string: gatewayURL)
        let scheme = (parsed?.scheme ?? "http").lowercased()
        let host = (parsed?.host ?? "").lowercased()
        let port = parsed?.port ?? (scheme == "https" ? 443 : 80)
        let isDefaultPort = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        self.gatewayHost = host
        self.gatewayOrigin = isDefaultPort ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
        super.init()
    }

    /// 说明：绑定主窗口的 WKWebView 实例。
    /// 作用：后续用于读取登录 Cookie 和回调前端状态。
    func bind(webView: WKWebView) {
        self.webView = webView
    }

    /// 说明：清空内存中的所有敏感凭据。
    /// 作用：在应用退出时调用，防止敏感信息滞留。
    func shutdown() {
        cachedUsername = ""
        cachedPassword = ""
        pendingSessionCookie = ""
    }

    /// 说明：判断给定 URL 是否与固定网关地址同源。
    /// 作用：供窗口控制器区分同站导航与外部默认浏览器打开。
    func isSameOrigin(_ url: URL) -> Bool {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        let isDefaultPort = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        let candidate = isDefaultPort ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
        return candidate == gatewayOrigin
    }

    /// 说明：接收 WKWebView 前端通过 postMessage 发来的 JSON 事件。
    /// 作用：校验同源后分发按钮动作、密码提交与登录/退出同步。
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName else { return }
        if let frameURL = message.frameInfo.request.url, !isSameOrigin(frameURL) {
            return
        }
        guard let raw = message.body as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        switch type {
        case "ready":
            postStateToWebView()
        case "action":
            guard !busy, let action = obj["action"] as? String else { return }
            if action == "configure" {
                startConfigureCodex()
            } else if action == "diagnose" {
                startDiagnostics()
            } else if action == "clear" {
                startClearProxy()
            }
        case "password_submit":
            let user = ((obj["username"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let pass = (obj["password"] as? String) ?? ""
            let cookie = pendingSessionCookie
            pendingSessionCookie = ""
            guard !busy, !cookie.isEmpty, !user.isEmpty, !pass.isEmpty else { return }
            cachedUsername = user
            cachedPassword = pass
            launchConfigureWorker(sessionCookie: cookie, username: user, password: pass)
        case "password_cancel":
            pendingSessionCookie = ""
        case "login":
            let newUser = ((obj["username"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let newPass = (obj["password"] as? String) ?? ""
            if !cachedUsername.isEmpty && !newUser.isEmpty && cachedUsername != newUser {
                launchSilentClearWorker()
            }
            cachedUsername = newUser
            cachedPassword = newPass
            pendingSessionCookie = ""
        case "logout":
            cachedUsername = ""
            cachedPassword = ""
            pendingSessionCookie = ""
            launchSilentClearWorker()
        case "me":
            let user = ((obj["username"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !user.isEmpty && cachedUsername != user {
                cachedUsername = user
                cachedPassword = ""
            }
        case "unauth":
            cachedUsername = ""
            cachedPassword = ""
            pendingSessionCookie = ""
        default:
            break
        }
    }

    /// 说明：响应「一键配置 Codex」，读取登录 Cookie 并按需补输密码或直接开始配置。
    /// 作用：在主线程异步获取 WKHTTPCookieStore 中的 ai_gateway_session。
    private func startConfigureCodex() {
        guard let wv = webView else { return }
        setBusy(true)
        wv.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self = self else { return }
            let sessionCookie = self.extractSessionCookie(from: cookies)
            guard !sessionCookie.isEmpty else {
                self.setBusy(false)
                self.postReportModal(
                    title: "请先登录网关",
                    report: "未检测到网关登录状态，请先在页面中登录后再点击「一键配置 Codex」。",
                    ok: false
                )
                return
            }
            if !self.cachedUsername.isEmpty && !self.cachedPassword.isEmpty {
                self.launchConfigureWorker(
                    sessionCookie: sessionCookie,
                    username: self.cachedUsername,
                    password: self.cachedPassword
                )
                return
            }

            let targetGateway = self.gatewayURL
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let username = try GatewayHttpClient().fetchCurrentUser(
                        gatewayURL: targetGateway,
                        sessionCookie: sessionCookie
                    )
                    DispatchQueue.main.async {
                        self.setBusy(false)
                        self.cachedUsername = username
                        self.pendingSessionCookie = sessionCookie
                        self.postPasswordModal(username: username)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.setBusy(false)
                        self.postReportModal(
                            title: "无法配置本机 Codex",
                            report: error.localizedDescription,
                            ok: false
                        )
                    }
                }
            }
        }
    }

    /// 说明：在后台队列执行一键配置并在完成后回主线程展示结果弹窗。
    /// 作用：避免网络与文件读写阻塞 AppKit 主线程。
    private func launchConfigureWorker(sessionCookie: String, username: String, password: String) {
        setBusy(true)
        let req = ConfigureCodexRequest(
            gatewayURL: gatewayURL,
            sessionCookie: sessionCookie,
            username: username,
            password: password,
            codexDir: nil
        )
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = CodexConfigManager().configureCodex(request: req)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.setBusy(false)
                self.postReportModal(
                    title: res.ok ? "一键配置本机 Codex 成功" : "一键配置本机 Codex 失败",
                    report: res.reportText,
                    ok: res.ok
                )
            }
        }
    }

    /// 说明：后台执行只读连通性与冲突检查并弹出报告窗。
    /// 作用：响应「检测冲突」按钮。
    private func startDiagnostics() {
        setBusy(true)
        let targetGateway = gatewayURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = CodexConfigManager().runDiagnostics(gatewayURL: targetGateway)
            let isClean = report.healthOk && report.proxyReachable
                && report.configTomlConflicts.isEmpty && report.envConflicts.isEmpty
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.setBusy(false)
                self.postReportModal(title: "冲突与连通性检测结果", report: report.summaryText, ok: isClean)
            }
        }
    }

    /// 说明：后台执行清理本机网关代理凭证并弹出报告窗。
    /// 作用：响应「清理代理」按钮。
    private func startClearProxy() {
        setBusy(true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = CodexConfigManager().clearGatewayCredentials()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.setBusy(false)
                self.postReportModal(title: "清理本机代理结果", report: res.reportText, ok: res.ok)
            }
        }
    }

    /// 说明：退出登录或切换账号时后台静默清理受管代理凭证。
    /// 作用：防串号且不打断页面交互。
    private func launchSilentClearWorker() {
        DispatchQueue.global(qos: .utility).async {
            _ = CodexConfigManager().clearGatewayCredentials()
        }
    }

    /// 说明：从 Cookie 列表中提取匹配当前网关域名的 ai_gateway_session 值。
    /// 作用：精准识别当前管理台登录态。
    private func extractSessionCookie(from cookies: [HTTPCookie]) -> String {
        for cookie in cookies where cookie.name == "ai_gateway_session" {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domain == gatewayHost || gatewayHost.hasSuffix("." + domain) {
                if !cookie.value.isEmpty {
                    return cookie.value
                }
            }
        }
        return ""
    }

    /// 说明：更新忙碌标记并同步到网页卡片按钮状态。
    /// 作用：执行期间禁用按钮并显示「配置中…」。
    private func setBusy(_ value: Bool) {
        busy = value
        postStateToWebView()
    }

    /// 说明：向前端回调当前忙碌状态。
    /// 作用：响应 ready 握手与任务状态变更。
    private func postStateToWebView() {
        postToWebView(["type": "state", "busy": busy])
    }

    /// 说明：通知前端打开同款密码补输网页弹窗。
    /// 作用：在重启免登内存无密码时收集当前平台密码。
    private func postPasswordModal(username: String) {
        postToWebView(["type": "open_password_modal", "username": username])
    }

    /// 说明：通知前端打开同款结果报告网页弹窗。
    /// 作用：统一展示配置、检测、清理结果与错误提示。
    private func postReportModal(title: String, report: String, ok: Bool) {
        postToWebView([
            "type": "open_report_modal",
            "title": title,
            "report": report,
            "ok": ok
        ])
    }

    /// 说明：将字典安全序列化为 JSON 并调用页面 window.__gwDesktopReceive。
    /// 作用：实现宿主向 WKWebView 的可靠单向推送。
    private func postToWebView(_ payload: [String: Any]) {
        guard let wv = webView,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        let js = "window.__gwDesktopReceive && window.__gwDesktopReceive(\(json));"
        wv.evaluateJavaScript(js, completionHandler: nil)
    }
}
