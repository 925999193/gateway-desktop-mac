import Foundation

/// 说明：一键配置 macOS 本机 Codex 的请求参数结构。
/// 作用：汇总网关地址、会话 Cookie、内存代理账密及可选测试目录。
struct ConfigureCodexRequest {
    /// 说明：网关基础地址。
    /// 作用：用于请求 /health、CA 下载与 /api/codex/client-auth。
    let gatewayURL: String
    /// 说明：从 WKHTTPCookieStore 读取的 ai_gateway_session Cookie 值。
    /// 作用：向网关证明当前登录态。
    let sessionCookie: String
    /// 说明：当前平台登录用户名。
    /// 作用：经 URL 编码后写入 .env 代理 Basic 鉴权。
    let username: String
    /// 说明：当前内存持有的平台登录密码（绝不落盘到应用设置）。
    /// 作用：经 URL 编码后写入 .env 代理 Basic 鉴权。
    let password: String
    /// 说明：可选自定义 .codex 目录（为空时使用 ~/.codex）。
    /// 作用：支撑离线单元测试隔离运行。
    let codexDir: URL?
}

/// 说明：auth.json 与 .env 本地落盘计划结构。
/// 作用：便于主流程与离线单元测试复用同一套真实落盘逻辑。
struct CodexFileWritePlan {
    /// 说明：目标 .codex 目录。
    /// 作用：确定 auth.json、.env 及其 .bak 备份路径。
    let codexDir: URL
    /// 说明：网关下发的标准 auth.json UTF-8 原文。
    /// 作用：原子写入 auth.json。
    let authJsonRaw: String
    /// 说明：解析后的实际代理主机。
    /// 作用：拼接 HTTP_PROXY 与 HTTPS_PROXY。
    let proxyHost: String
    /// 说明：解析后的实际代理端口。
    /// 作用：拼接 HTTP_PROXY 与 HTTPS_PROXY。
    let proxyPort: UInt16
    /// 说明：网关 URL 主机名。
    /// 作用：非回环地址时追加到 NO_PROXY。
    let gatewayHost: String
    /// 说明：平台用户名。
    /// 作用：经 RFC 3986 URL 编码写入代理 URL。
    let username: String
    /// 说明：平台密码。
    /// 作用：经 RFC 3986 URL 编码写入代理 URL。
    let password: String
    /// 说明：合并证书包 gateway-ca-bundle.pem 的完整 POSIX 路径。
    /// 作用：写入 .env 的 SSL_CERT_FILE。
    let caBundlePath: String
}

/// 说明：auth.json 与 .env 落盘回执结构。
/// 作用：记录落盘路径与是否生成备份文件。
struct CodexFileWriteOutcome {
    /// 说明：写入的 auth.json 路径。
    /// 作用：展示在配置报告中。
    let authJsonPath: String
    /// 说明：写入的 .env 路径。
    /// 作用：展示在配置报告中。
    let envPath: String
    /// 说明：本次是否因存在非网关原文件而备份了 auth.json.bak。
    /// 作用：提示用户原有登录凭证已安全保留。
    let authJsonBackedUp: Bool
    /// 说明：本次是否对原 .env 生成了 .env.bak。
    /// 作用：提示用户原有配置已备份。
    let envBackedUp: Bool
}

/// 说明：一键配置总执行结果结构。
/// 作用：返回成功态与可直接展示在网页结果弹窗的完整中文报告。
struct ConfigureCodexResult {
    /// 说明：整体配置是否成功。
    /// 作用：决定弹窗状态徽标颜色。
    let ok: Bool
    /// 说明：完整中文配置报告或失败原因。
    /// 作用：包含代理、账号、证书、冲突检测与重启 Codex 提示。
    let reportText: String
}

/// 说明：清理本机网关代理凭证（防串号）的执行结果结构。
/// 作用：反馈 .env 与 auth.json 的清理和保留明细。
struct ClearCredentialsResult {
    /// 说明：清理过程是否成功。
    /// 作用：决定弹窗成功或错误状态。
    let ok: Bool
    /// 说明：是否修改了 .env 文件。
    /// 作用：用于报告展示与单元测试断言。
    let envModified: Bool
    /// 说明：修改 .env 前是否生成了 .env.bak。
    /// 作用：确认保留了旧内容备份。
    let envBackedUp: Bool
    /// 说明：从 .env 移除的受管代理键行数。
    /// 作用：展示本次清理条目数。
    let removedEnvCount: Int
    /// 说明：是否删除了网关托管态 auth.json。
    /// 作用：确认清理了网关下发凭证。
    let authJsonDeleted: Bool
    /// 说明：是否保留了用户原生的非网关 auth.json。
    /// 作用：确认不会误删用户自己的 OpenAI 登录文件。
    let authJsonPreserved: Bool
    /// 说明：可直接展示在弹窗中的中文报告。
    /// 作用：反馈清理详情。
    let reportText: String
}

/// 说明：macOS 本机 Codex 配置编排与清理管理器类。
/// 作用：串联探活、CA 合并、拉取 auth.json、更新 .env、只读诊断及退出防串号清理。
final class CodexConfigManager {
    /// 说明：受本工具管理的 .env 环境变量键集合（大写）。
    /// 作用：更新与清理时大小写无关地移除重复键，且绝不写入 CODEX_ 前缀变量。
    private static let managedEnvKeys: Set<String> = [
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "NO_PROXY",
        "SSL_CERT_FILE"
    ]

    /// 说明：对代理用户名或密码执行 RFC 3986 百分号编码。
    /// 作用：保证特殊字符（@、:、/、?、#、% 等）与中文在代理 URL 中安全无歧义。
    static func urlEncodeComponent(_ input: String) -> String {
        var out = ""
        for byte in input.utf8 {
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    /// 说明：执行一键配置 macOS 本机 Codex 的完整流程。
    /// 作用：依次调用 /health、CA 合并、/api/codex/client-auth、落盘写入与只读诊断。
    func configureCodex(request: ConfigureCodexRequest) -> ConfigureCodexResult {
        let http = GatewayHttpClient()
        let certBuilder = CertBundleBuilder()
        let diagnostics = CodexDiagnostics()
        let targetDir = request.codexDir ?? CertBundleBuilder.defaultCodexDir()

        do {
            let health = try http.checkHealth(gatewayURL: request.gatewayURL)
            let caPEM = try http.downloadCaCert(gatewayURL: request.gatewayURL, caPath: health.caCertDownloadPath)
            let certResult = try certBuilder.build(gatewayCaPEM: caPEM, codexDir: targetDir)
            let clientAuth = try http.fetchCodexClientAuth(
                gatewayURL: request.gatewayURL,
                sessionCookie: request.sessionCookie
            )

            let plan = CodexFileWritePlan(
                codexDir: targetDir,
                authJsonRaw: clientAuth.authJsonRaw,
                proxyHost: health.proxyHost,
                proxyPort: health.proxyPort,
                gatewayHost: health.gatewayHost,
                username: request.username,
                password: request.password,
                caBundlePath: certResult.bundlePath
            )
            let files = try applyCodexFiles(plan: plan)
            let diag = diagnostics.runWithProxy(
                proxyHost: health.proxyHost,
                proxyPort: health.proxyPort,
                codexDir: targetDir
            )

            let accountLabel: String
            if !clientAuth.account.email.isEmpty && !clientAuth.account.subscriptionTier.isEmpty {
                accountLabel = "\(clientAuth.account.email)（\(clientAuth.account.subscriptionTier)）"
            } else if !clientAuth.account.email.isEmpty {
                accountLabel = clientAuth.account.email
            } else if !clientAuth.account.name.isEmpty {
                accountLabel = clientAuth.account.name
            } else {
                accountLabel = "网关已分配可用账号"
            }

            var lines: [String] = []
            lines.append("本机 macOS Codex 网关配置已完成！")
            lines.append("")
            lines.append("【配置摘要】")
            lines.append("- 网关代理：http://\(health.proxyHost):\(health.proxyPort)（当前用户：\(request.username)）")
            lines.append("- 托管 Codex 账号：\(accountLabel)")
            lines.append("- 证书包：\(certResult.bundlePath)（共 \(certResult.totalCertCount) 张根证书，含系统根 \(certResult.systemCertCount) 张）")
            lines.append("- 网关 CA 指纹：\(certResult.gatewayCaFingerprint)")
            lines.append("- 认证文件：\(files.authJsonPath)\(files.authJsonBackedUp ? "（原文件已备份为 auth.json.bak）" : "")")
            lines.append("- 环境文件：\(files.envPath)\(files.envBackedUp ? "（原文件已备份为 .env.bak）" : "")")
            lines.append("")
            lines.append(diag.summaryText)
            lines.append("")
            lines.append("【重要提示】")
            lines.append("请完全关闭并重新打开 Codex（终端 / IDE / 桌面端）使新配置生效。")
            return ConfigureCodexResult(ok: true, reportText: lines.joined(separator: "\n"))
        } catch {
            return ConfigureCodexResult(ok: false, reportText: error.localizedDescription)
        }
    }

    /// 说明：执行 auth.json 与 .env 的备份及无 BOM UTF-8 + LF 原子写入（权限 0600）。
    /// 作用：供主配置流程与离线单元测试直接复用。
    func applyCodexFiles(plan: CodexFileWritePlan) throws -> CodexFileWriteOutcome {
        let fm = FileManager.default
        try fm.createDirectory(
            at: plan.codexDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let authURL = plan.codexDir.appendingPathComponent("auth.json")
        let authBakURL = plan.codexDir.appendingPathComponent("auth.json.bak")
        var authBackedUp = false
        if fm.fileExists(atPath: authURL.path),
           let existingAuth = try? String(contentsOf: authURL, encoding: .utf8),
           !Self.isGatewayManagedAuth(existingAuth) {
            try atomicWriteUTF8(existingAuth, to: authBakURL, posixPermissions: 0o600)
            authBackedUp = true
        }
        try atomicWriteUTF8(plan.authJsonRaw, to: authURL, posixPermissions: 0o600)

        let envURL = plan.codexDir.appendingPathComponent(".env")
        let envBakURL = plan.codexDir.appendingPathComponent(".env.bak")
        var envBackedUp = false
        var preservedLines: [String] = []
        if fm.fileExists(atPath: envURL.path),
           let existingEnv = try? String(contentsOf: envURL, encoding: .utf8) {
            try atomicWriteUTF8(existingEnv, to: envBakURL, posixPermissions: 0o600)
            envBackedUp = true
            let filtered = filterManagedEnvLines(existingEnv)
            preservedLines = filtered.keptLines
        }

        let encUser = Self.urlEncodeComponent(plan.username)
        let encPass = Self.urlEncodeComponent(plan.password)
        let proxyURL = "http://\(encUser):\(encPass)@\(plan.proxyHost):\(plan.proxyPort)"
        let noProxy = buildNoProxyValue(gatewayHost: plan.gatewayHost)
        let certLineValue = plan.caBundlePath.contains(" ") ? "\"\(plan.caBundlePath)\"" : plan.caBundlePath

        var outputLines = preservedLines
        while let last = outputLines.last, last.isEmpty {
            outputLines.removeLast()
        }
        outputLines.append("HTTP_PROXY=\(proxyURL)")
        outputLines.append("HTTPS_PROXY=\(proxyURL)")
        outputLines.append("NO_PROXY=\(noProxy)")
        outputLines.append("SSL_CERT_FILE=\(certLineValue)")

        let envContent = outputLines.joined(separator: "\n") + "\n"
        try atomicWriteUTF8(envContent, to: envURL, posixPermissions: 0o600)

        return CodexFileWriteOutcome(
            authJsonPath: authURL.path,
            envPath: envURL.path,
            authJsonBackedUp: authBackedUp,
            envBackedUp: envBackedUp
        )
    }

    /// 说明：先请求 /health 解析代理端口，再执行只读连通性与冲突检查。
    /// 作用：响应「检测冲突」按钮，不修改任何本地文件。
    func runDiagnostics(gatewayURL: String, codexDir: URL? = nil) -> DiagnosticsReport {
        let http = GatewayHttpClient()
        let diagnostics = CodexDiagnostics()
        do {
            let health = try http.checkHealth(gatewayURL: gatewayURL)
            return diagnostics.runWithProxy(
                proxyHost: health.proxyHost,
                proxyPort: health.proxyPort,
                codexDir: codexDir
            )
        } catch {
            return diagnostics.runLocalConflictsOnly(
                proxyErrorDetail: error.localizedDescription,
                codexDir: codexDir
            )
        }
    }

    /// 说明：清理本机网关受管代理变量与网关托管态 auth.json，保留用户自定义项。
    /// 作用：响应「清理代理」按钮及退出登录/切号防串号逻辑。
    func clearGatewayCredentials(codexDir: URL? = nil) -> ClearCredentialsResult {
        let fm = FileManager.default
        let targetDir = codexDir ?? CertBundleBuilder.defaultCodexDir()
        let envURL = targetDir.appendingPathComponent(".env")
        let envBakURL = targetDir.appendingPathComponent(".env.bak")
        let authURL = targetDir.appendingPathComponent("auth.json")

        var envModified = false
        var envBackedUp = false
        var removedCount = 0
        var authDeleted = false
        var authPreserved = false

        do {
            if fm.fileExists(atPath: envURL.path),
               let existingEnv = try? String(contentsOf: envURL, encoding: .utf8) {
                let filtered = filterManagedEnvLines(existingEnv)
                removedCount = filtered.removedCount
                if removedCount > 0 {
                    try atomicWriteUTF8(existingEnv, to: envBakURL, posixPermissions: 0o600)
                    envBackedUp = true
                    var kept = filtered.keptLines
                    while let last = kept.last, last.isEmpty {
                        kept.removeLast()
                    }
                    let nextText = kept.isEmpty ? "" : (kept.joined(separator: "\n") + "\n")
                    try atomicWriteUTF8(nextText, to: envURL, posixPermissions: 0o600)
                    envModified = true
                }
            }

            if fm.fileExists(atPath: authURL.path),
               let existingAuth = try? String(contentsOf: authURL, encoding: .utf8) {
                if Self.isGatewayManagedAuth(existingAuth) {
                    try fm.removeItem(at: authURL)
                    authDeleted = true
                } else {
                    authPreserved = true
                }
            }

            var lines: [String] = ["本机代理清理已完成："]
            if envModified {
                lines.append("- 已从 \(envURL.path) 移除 \(removedCount) 条网关代理/证书配置（原文件已备份为 .env.bak，其余自定义项已保留）。")
            } else {
                lines.append("- \(envURL.path) 中未发现受管网关代理配置，无需改动。")
            }
            if authDeleted {
                lines.append("- 已清理网关托管态 \(authURL.path)。")
            } else if authPreserved {
                lines.append("- 检测到 \(authURL.path) 为你自己的原生登录凭证，已完整保留未删除。")
            } else {
                lines.append("- 未检测到 \(authURL.path)。")
            }
            lines.append("")
            lines.append("请重新打开 Codex（终端 / IDE / 桌面端）使清理生效。")

            return ClearCredentialsResult(
                ok: true,
                envModified: envModified,
                envBackedUp: envBackedUp,
                removedEnvCount: removedCount,
                authJsonDeleted: authDeleted,
                authJsonPreserved: authPreserved,
                reportText: lines.joined(separator: "\n")
            )
        } catch {
            return ClearCredentialsResult(
                ok: false,
                envModified: envModified,
                envBackedUp: envBackedUp,
                removedEnvCount: removedCount,
                authJsonDeleted: authDeleted,
                authJsonPreserved: authPreserved,
                reportText: "清理本机代理失败：\(error.localizedDescription)"
            )
        }
    }

    /// 说明：判断 auth.json 内容是否属于网关下发或占位的托管凭证。
    /// 作用：覆盖备份和退出清理时保护用户原生 OpenAI 登录凭证不被误删。
    static func isGatewayManagedAuth(_ content: String) -> Bool {
        content.contains("rt_gateway_managed") || content.contains("rt_gateway_placeholder")
    }

    /// 说明：构造 NO_PROXY 值并在网关主机非回环时自动追加。
    /// 作用：避免本机回环和局域网网关管理接口误走代理。
    private func buildNoProxyValue(gatewayHost: String) -> String {
        var items = ["localhost", "127.0.0.1", "::1"]
        let lower = gatewayHost.lowercased()
        if !lower.isEmpty && !items.contains(lower) {
            items.append(gatewayHost)
        }
        return items.joined(separator: ",")
    }

    /// 说明：过滤 .env 中受管代理与证书键，保留所有其他自定义行与注释。
    /// 作用：兼容大小写重复键及行首可选 export 写法。
    private func filterManagedEnvLines(_ content: String) -> (keptLines: [String], removedCount: Int) {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var kept: [String] = []
        var removed = 0
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                kept.append(line)
                continue
            }
            let body: String
            if trimmed.hasPrefix("export ") || trimmed.hasPrefix("export\t") {
                body = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else {
                body = trimmed
            }
            if let eqIdx = body.firstIndex(of: "=") {
                let key = body[..<eqIdx].trimmingCharacters(in: .whitespaces).uppercased()
                if Self.managedEnvKeys.contains(key) {
                    removed += 1
                    continue
                }
            }
            kept.append(line)
        }
        return (kept, removed)
    }

    /// 说明：以无 BOM UTF-8 + LF 原子写入文件并设置指定 POSIX 权限。
    /// 作用：保护 .env 与 auth.json 中的敏感凭据仅当前用户可读。
    private func atomicWriteUTF8(_ text: String, to destination: URL, posixPermissions: Int) throws {
        let lfText = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard let data = lfText.data(using: .utf8) else {
            throw GatewayClientError.invalidResponse("无法编码文件内容为 UTF-8。")
        }
        let tmpURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tmpURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: posixPermissions], ofItemAtPath: tmpURL.path)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmpURL)
        } else {
            try FileManager.default.moveItem(at: tmpURL, to: destination)
        }
    }
}
