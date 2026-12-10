import AppKit

/// 说明：macOS 应用主委托类。
/// 作用：协调单实例唤醒、顶部菜单栏图标（打开/退出）、主菜单快捷键及窗口生命周期。
final class GatewayAppDelegate: NSObject, NSApplicationDelegate {
    /// 说明：桥接控制器实例。
    /// 作用：贯穿应用生命周期保存登录态内存缓存与任务编排。
    private let bridge = GatewayBridgeController()
    /// 说明：主窗口控制器实例。
    /// 作用：托管主窗口与全客户区 WKWebView。
    private var windowController: GatewayWindowController?
    /// 说明：macOS 顶部状态栏图标项。
    /// 作用：窗口隐藏后仍可随时通过顶部菜单栏恢复或彻底退出。
    private var statusItem: NSStatusItem?

    /// 说明：应用启动完成回调，执行单实例检测、构建菜单栏、主菜单与窗口。
    /// 作用：若已有同 BundleID 实例运行则前置唤醒旧实例并退出自身。
    func applicationDidFinishLaunching(_ notification: Notification) {
        if activateExistingInstanceIfNeeded() {
            NSApp.terminate(nil)
            return
        }

        setupMainMenu()
        setupStatusBarItem()
        let controller = GatewayWindowController(bridge: bridge)
        windowController = controller
        controller.showAndActivate()
    }

    /// 说明：响应点击 Dock 图标重新打开窗口事件。
    /// 作用：窗口隐藏到菜单栏后点 Dock 图标也能立即恢复。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController?.showAndActivate()
        return true
    }

    /// 说明：最后一个窗口隐藏后保持应用常驻菜单栏。
    /// 作用：仅当用户在菜单栏点击「退出」或系统关机时才真正结束进程。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 说明：应用退出前清理内存凭据与状态栏图标。
    /// 作用：确保敏感密码及时清零。
    func applicationWillTerminate(_ notification: Notification) {
        bridge.shutdown()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// 说明：响应菜单栏「打开」项点击。
    /// 作用：恢复并前置主窗口。
    @objc private func handleMenuOpen() {
        windowController?.showAndActivate()
    }

    /// 说明：响应菜单栏「刷新页面」或 Cmd+R。
    /// 作用：重新加载当前网关管理台页面。
    @objc private func handleMenuReload() {
        windowController?.reloadPage()
    }

    /// 说明：响应菜单栏「退出」项点击。
    /// 作用：作为用户彻底退出应用的明确入口。
    @objc private func handleMenuQuit() {
        NSApp.terminate(nil)
    }

    /// 说明：检查是否已有同 BundleID 实例正在运行并尝试前置激活。
    /// 作用：实现单实例运行，重复双击应用图标直接唤醒已有窗口。
    private func activateExistingInstanceIfNeeded() -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
            return false
        }
        let currentPid = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        for app in running where app.processIdentifier != currentPid {
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            return true
        }
        return false
    }

    /// 说明：创建 macOS 顶部状态栏图标与下拉菜单（打开 / 退出）。
    /// 作用：提供与 Windows 系统托盘对等的常驻入口。
    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let iconURL = Bundle.main.url(forResource: "menubar-icon", withExtension: "png"),
               let image = NSImage(contentsOf: iconURL) {
                image.size = NSSize(width: 18, height: 18)
                image.isTemplate = false
                button.image = image
            } else {
                button.title = "AI"
            }
            button.toolTip = "AI 网关"
        }

        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开", action: #selector(handleMenuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出", action: #selector(handleMenuQuit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    /// 说明：构建精简主菜单，保障 WKWebView 内标准编辑快捷键（Cmd+C/V/X/A/Z/R/W）可用。
    /// 作用：解决无 Storyboard 的纯代码 AppKit 应用默认缺少复制粘贴快捷键的问题。
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "AI 网关")
        let hideItem = NSMenuItem(title: "隐藏 AI 网关", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hideItem)
        appMenu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出 AI 网关", action: #selector(handleMenuQuit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "视图")
        let reloadItem = NSMenuItem(title: "刷新页面", action: #selector(handleMenuReload), keyEquivalent: "r")
        reloadItem.target = self
        viewMenu.addItem(reloadItem)
        let closeItem = NSMenuItem(title: "隐藏窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        viewMenu.addItem(closeItem)
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

/// 说明：macOS 桌面应用进程主入口。
/// 作用：初始化 NSApplication、绑定 GatewayAppDelegate 并启动主消息循环。
@main
struct GatewayMacAppMain {
    /// 说明：程序主入口静态方法。
    /// 作用：配置常规桌面激活策略并运行事件循环。
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = GatewayAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
