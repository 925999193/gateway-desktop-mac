import AppKit
import WebKit

/// 说明：macOS 主窗口与全窗口 WKWebView 控制器类。
/// 作用：管理 1200x800 主窗口、隐藏到菜单栏、同源与外链导航及脚本注入。
final class GatewayWindowController: NSObject, NSWindowDelegate, WKUIDelegate, WKNavigationDelegate {
    /// 说明：主应用窗口实例。
    /// 作用：承载全客户区 WKWebView，点关闭仅隐藏不退出。
    let window: NSWindow
    /// 说明：内置 WKWebView 视图实例。
    /// 作用：加载固定网关管理台并运行侧栏卡片与网页弹窗脚本。
    let webView: WKWebView
    /// 说明：桥接消息与 Codex 任务控制器。
    /// 作用：处理前端卡片按钮、登录态内存同步与后台配置编排。
    let bridge: GatewayBridgeController

    /// 说明：初始化窗口、配置 WKWebView 与注入同源桥接脚本并加载网关首页。
    /// 作用：应用启动时构建完整可用的桌面交互界面。
    init(bridge: GatewayBridgeController) {
        self.bridge = bridge

        let contentController = WKUserContentController()
        let modalUserScript = WKUserScript(
            source: GatewayWebScripts.modalScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        let bridgeUserScript = WKUserScript(
            source: GatewayWebScripts.bridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(modalUserScript)
        contentController.addUserScript(bridgeUserScript)
        contentController.add(bridge, name: GatewayBridgeController.handlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        self.window = NSWindow(contentRect: frame, styleMask: styleMask, backing: .buffered, defer: false)
        self.webView = WKWebView(frame: frame, configuration: config)
        super.init()

        window.title = "AI 网关"
        window.minSize = NSSize(width: 860, height: 600)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.autoresizingMask = [.width, .height]
        window.contentView = webView

        bridge.bind(webView: webView)
        if let url = URL(string: bridge.gatewayURL + "/") {
            webView.load(URLRequest(url: url))
        }
    }

    /// 说明：显示并前置激活主窗口。
    /// 作用：响应菜单栏「打开」、Dock 点击与单实例重复唤醒。
    func showAndActivate() {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 说明：刷新当前管理台网页。
    /// 作用：响应 Cmd+R 快捷键，在网络恢复后手动重载。
    func reloadPage() {
        if webView.url != nil {
            webView.reload()
        } else if let url = URL(string: bridge.gatewayURL + "/") {
            webView.load(URLRequest(url: url))
        }
    }

    /// 说明：拦截窗口左上角红叉关闭事件并隐藏到菜单栏。
    /// 作用：对齐 Windows 版「点 X 最小化到托盘、仅从托盘退出」体验。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window.orderOut(nil)
        return false
    }

    /// 说明：处理页面请求打开新窗口（target="_blank" / window.open）。
    /// 作用：同源链接在当前窗口打开，外部 HTTP(S) 链接交给 macOS 默认浏览器。
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if bridge.isSameOrigin(url) {
            webView.load(navigationAction.request)
        } else if url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    /// 说明：处理页面加载失败并展示清晰可重试的错误提示页。
    /// 作用：当内网网关暂不可达时避免纯白屏，方便排查局域网连通性。
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        let escapedURL = bridge.gatewayURL
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        let escapedErr = error.localizedDescription
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        let html = """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><style>
        body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;background:#f7f8fa;color:#18232d;font-family:"PingFang SC",-apple-system,sans-serif;}
        .box{max-width:460px;background:#fff;border:1px solid #dce2e8;border-radius:16px;padding:24px 26px;box-shadow:0 12px 32px rgba(15,23,42,.08);}
        h2{margin:0 0 10px;font-size:18px;} p{margin:0 0 12px;font-size:13px;line-height:1.6;color:#4b5865;}
        button{height:36px;padding:0 18px;border:none;border-radius:8px;background:#2563eb;color:#fff;font-size:13px;font-weight:600;cursor:pointer;}
        </style></head><body><div class="box">
        <h2>无法连接到 AI 网关</h2>
        <p>目标地址：<code>\(escapedURL)</code><br>错误详情：\(escapedErr)</p>
        <p>请确认当前 Mac 与局域网网关处于同一网络，且未开启拦截 192.168.* 的系统代理。</p>
        <button onclick="location.href='\(escapedURL)/'">重新连接</button>
        </div></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }
}
