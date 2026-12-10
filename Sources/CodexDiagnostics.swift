import Darwin
import Foundation

/// 说明：macOS 只读连通性与配置冲突诊断报告结构。
/// 作用：汇总代理 TCP 探测结果、config.toml 冲突、进程与 Shell 环境变量冲突及展示文本。
struct DiagnosticsReport {
    /// 说明：/health 接口或参数解析是否正常。
    /// 作用：区分网关不可达与代理端口探测失败。
    let healthOk: Bool
    /// 说明：被探测的实际代理主机。
    /// 作用：展示在诊断报告中。
    let proxyHost: String
    /// 说明：被探测的代理端口。
    /// 作用：展示在诊断报告中。
    let proxyPort: UInt16
    /// 说明：代理端口 TCP 是否探测连通。
    /// 作用：直观反馈局域网代理通道是否可用。
    let proxyReachable: Bool
    /// 说明：TCP 建连耗时（毫秒）。
    /// 作用：辅助观察局域网延迟。
    let proxyLatencyMs: Int64
    /// 说明：TCP 探测详情说明。
    /// 作用：说明成功耗时或具体失败原因。
    let proxyProbeDetail: String
    /// 说明：~/.codex/config.toml 中检测到的未注释冲突项。
    /// 作用：提醒用户手动排查 openai_base_url / model_provider。
    let configTomlConflicts: [String]
    /// 说明：进程及 Shell 启动文件中检测到的冲突环境变量项。
    /// 作用：提醒用户排查可能覆盖 .codex/.env 的外部环境变量。
    let envConflicts: [String]
    /// 说明：面向弹窗展示的完整中文报告文本。
    /// 作用：直接传入网页结果弹窗展示或复制。
    let summaryText: String
}

/// 说明：macOS 只读连通性与冲突检查器类。
/// 作用：非阻塞 TCP 探活、只读扫描 config.toml 与 Shell 环境变量，绝不修改任何文件。
final class CodexDiagnostics {
    /// 说明：需只读排查的冲突环境变量名称集合（大写规范名）。
    /// 作用：识别会覆盖 .codex/.env 代理或证书配置的外部变量。
    private static let conflictEnvKeys: Set<String> = [
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "SSL_CERT_FILE",
        "CODEX_CA_CERTIFICATE"
    ]

    /// 说明：执行基于已知代理主机和端口的完整只读诊断。
    /// 作用：供一键配置完成及「检测冲突」按钮共用，支持自定义目录便于单元测试。
    func runWithProxy(
        proxyHost: String,
        proxyPort: UInt16,
        codexDir: URL? = nil,
        homeDirForShellScan: URL? = nil,
        processEnvironment: [String: String]? = nil
    ) -> DiagnosticsReport {
        let targetCodexDir = codexDir ?? CertBundleBuilder.defaultCodexDir()
        let probe = probeTCP(host: proxyHost, port: proxyPort, timeoutMs: 3000)
        let configConflicts = Self.scanConfigTomlConflicts(in: targetCodexDir)
        let envConflicts = Self.scanEnvironmentConflicts(
            processEnv: processEnvironment ?? ProcessInfo.processInfo.environment,
            homeDir: homeDirForShellScan ?? FileManager.default.homeDirectoryForCurrentUser
        )
        let summary = formatSummary(
            healthOk: true,
            proxyHost: proxyHost,
            proxyPort: proxyPort,
            proxyReachable: probe.reachable,
            probeDetail: probe.detail,
            configConflicts: configConflicts,
            envConflicts: envConflicts
        )
        return DiagnosticsReport(
            healthOk: true,
            proxyHost: proxyHost,
            proxyPort: proxyPort,
            proxyReachable: probe.reachable,
            proxyLatencyMs: probe.latencyMs,
            proxyProbeDetail: probe.detail,
            configTomlConflicts: configConflicts,
            envConflicts: envConflicts,
            summaryText: summary
        )
    }

    /// 说明：在无法请求 /health 时仅执行本地只读冲突排查。
    /// 作用：网关离线时仍可帮用户检查 config.toml 与外部环境变量。
    func runLocalConflictsOnly(
        proxyErrorDetail: String,
        codexDir: URL? = nil,
        homeDirForShellScan: URL? = nil
    ) -> DiagnosticsReport {
        let targetCodexDir = codexDir ?? CertBundleBuilder.defaultCodexDir()
        let configConflicts = Self.scanConfigTomlConflicts(in: targetCodexDir)
        let envConflicts = Self.scanEnvironmentConflicts(
            processEnv: ProcessInfo.processInfo.environment,
            homeDir: homeDirForShellScan ?? FileManager.default.homeDirectoryForCurrentUser
        )
        let summary = formatSummary(
            healthOk: false,
            proxyHost: "",
            proxyPort: 0,
            proxyReachable: false,
            probeDetail: proxyErrorDetail,
            configConflicts: configConflicts,
            envConflicts: envConflicts
        )
        return DiagnosticsReport(
            healthOk: false,
            proxyHost: "",
            proxyPort: 0,
            proxyReachable: false,
            proxyLatencyMs: 0,
            proxyProbeDetail: proxyErrorDetail,
            configTomlConflicts: configConflicts,
            envConflicts: envConflicts,
            summaryText: summary
        )
    }

    /// 说明：只读扫描 <codexDir>/config.toml 中未注释的 openai_base_url 或 model_provider。
    /// 作用：发现可能绕开网关转发的自定义端点配置（绝不修改文件）。
    static func scanConfigTomlConflicts(in codexDir: URL) -> [String] {
        let tomlURL = codexDir.appendingPathComponent("config.toml")
        guard let content = try? String(contentsOf: tomlURL, encoding: .utf8) else {
            return []
        }
        var conflicts: [String] = []
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (idx, rawLine) in lines.enumerated() {
            let uncommented = stripTomlComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if uncommented.isEmpty {
                continue
            }
            guard let eqIdx = uncommented.firstIndex(of: "=") else {
                continue
            }
            let key = uncommented[..<eqIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if key == "openai_base_url" || key == "model_provider" {
                conflicts.append("config.toml 第 \(idx + 1) 行：\(uncommented)")
            }
        }
        return conflicts
    }

    /// 说明：只读扫描当前进程环境变量及常见 macOS Shell 启动文件中的冲突代理/证书变量。
    /// 作用：提醒用户清理高优先级外部环境变量，并在展示代理 URL 时对密码脱敏。
    static func scanEnvironmentConflicts(processEnv: [String: String], homeDir: URL) -> [String] {
        var conflicts: [String] = []
        for (key, value) in processEnv.sorted(by: { $0.key < $1.key }) {
            let upper = key.uppercased()
            guard conflictEnvKeys.contains(upper), !value.isEmpty else {
                continue
            }
            conflicts.append("当前进程环境变量 \(key)=\(maskProxyPassword(value))")
        }

        let shellFiles = [".zshrc", ".zprofile", ".bash_profile", ".bashrc", ".profile"]
        for fileName in shellFiles {
            let fileURL = homeDir.appendingPathComponent(fileName)
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }
            let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for (idx, rawLine) in lines.enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    continue
                }
                let body = stripExportPrefix(trimmed)
                guard let eqIdx = body.firstIndex(of: "=") else {
                    continue
                }
                let key = body[..<eqIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if conflictEnvKeys.contains(key.uppercased()) {
                    let val = String(body[body.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    conflicts.append("~\(fileName) 第 \(idx + 1) 行：\(key)=\(maskProxyPassword(val))")
                }
            }
        }
        return conflicts
    }

    /// 说明：对代理 URL 中的 user:password 段执行密码脱敏。
    /// 作用：防止在冲突报告中明文回显第三方代理密码。
    static func maskProxyPassword(_ value: String) -> String {
        guard let schemeEnd = value.range(of: "://"),
              let atRange = value.range(of: "@", range: schemeEnd.upperBound..<value.endIndex),
              let colonRange = value.range(of: ":", range: schemeEnd.upperBound..<atRange.lowerBound) else {
            return value
        }
        return String(value[..<colonRange.upperBound]) + "******" + String(value[atRange.lowerBound...])
    }

    /// 说明：执行带超时的非阻塞 POSIX TCP 建连探测。
    /// 作用：确认本机到网关代理端口的网络连通性。
    private func probeTCP(host: String, port: UInt16, timeoutMs: Int32) -> (reachable: Bool, latencyMs: Int64, detail: String) {
        let start = Date()
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var resultList: UnsafeMutablePointer<addrinfo>?
        let portStr = String(port)
        let gaiStatus = getaddrinfo(host, portStr, &hints, &resultList)
        guard gaiStatus == 0, let firstAddr = resultList else {
            return (false, 0, "无法解析代理主机 \(host)")
        }
        defer { freeaddrinfo(firstAddr) }

        var ptr: UnsafeMutablePointer<addrinfo>? = firstAddr
        var lastError = "连接失败"
        while let current = ptr {
            let sock = socket(current.pointee.ai_family, current.pointee.ai_socktype, current.pointee.ai_protocol)
            if sock >= 0 {
                let flags = fcntl(sock, F_GETFL, 0)
                _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)
                let rc = connect(sock, current.pointee.ai_addr, current.pointee.ai_addrlen)
                if rc == 0 {
                    close(sock)
                    let ms = Int64(Date().timeIntervalSince(start) * 1000)
                    return (true, ms, "已连通 \(host):\(port)（耗时 \(ms) ms）")
                }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
                    let polled = poll(&pfd, 1, timeoutMs)
                    if polled > 0 {
                        var soErr: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        getsockopt(sock, SOL_SOCKET, SO_ERROR, &soErr, &len)
                        if soErr == 0 {
                            close(sock)
                            let ms = Int64(Date().timeIntervalSince(start) * 1000)
                            return (true, ms, "已连通 \(host):\(port)（耗时 \(ms) ms）")
                        }
                        lastError = String(cString: strerror(soErr))
                    } else if polled == 0 {
                        lastError = "连接超时（\(timeoutMs) ms）"
                    } else {
                        lastError = String(cString: strerror(errno))
                    }
                } else {
                    lastError = String(cString: strerror(errno))
                }
                close(sock)
            }
            ptr = current.pointee.ai_next
        }
        return (false, 0, "无法连通 \(host):\(port)（\(lastError)）")
    }

    /// 说明：去除 TOML 行中引号之外的 # 注释内容。
    /// 作用：避免误判注释行或字符串值中包含的 # 号。
    private static func stripTomlComment(_ line: String) -> String {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var out = ""
        for ch in line {
            if escaped {
                out.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                out.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "#" && !inSingle && !inDouble {
                break
            }
            out.append(ch)
        }
        return out
    }

    /// 说明：去除行首可选的 export 关键字。
    /// 作用：统一解析 Shell 启动脚本中的环境变量赋值行。
    private static func stripExportPrefix(_ line: String) -> String {
        if line.hasPrefix("export ") || line.hasPrefix("export\t") {
            return String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    /// 说明：格式化只读诊断报告中文文本。
    /// 作用：在「检测冲突」与「一键配置」弹窗中保持一致的清晰排版。
    private func formatSummary(
        healthOk: Bool,
        proxyHost: String,
        proxyPort: UInt16,
        proxyReachable: Bool,
        probeDetail: String,
        configConflicts: [String],
        envConflicts: [String]
    ) -> String {
        var lines: [String] = []
        lines.append("【代理连通性】")
        if healthOk {
            let statusIcon = proxyReachable ? "正常" : "异常"
            lines.append("- 状态：\(statusIcon)（\(proxyHost):\(proxyPort)）")
        } else {
            lines.append("- 状态：未能获取网关代理地址")
        }
        lines.append("- 详情：\(probeDetail)")
        lines.append("")
        lines.append("【config.toml 冲突检查（只读）】")
        if configConflicts.isEmpty {
            lines.append("- 未发现未注释的 openai_base_url 或 model_provider 冲突。")
        } else {
            for item in configConflicts {
                lines.append("- 发现冲突：\(item)")
            }
            lines.append("- 建议：请手动注释或移除上述配置项，避免流量绕过网关（本工具不会自动修改 config.toml）。")
        }
        lines.append("")
        lines.append("【环境变量冲突检查（只读）】")
        if envConflicts.isEmpty {
            lines.append("- 未发现冲突的 HTTP_PROXY / HTTPS_PROXY / SSL_CERT_FILE / CODEX_CA_CERTIFICATE。")
        } else {
            for item in envConflicts {
                lines.append("- 发现冲突：\(item)")
            }
            lines.append("- 建议：环境变量优先级高于 ~/.codex/.env，如生效异常请检查上述设置（本工具不会修改系统环境）。")
        }
        return lines.joined(separator: "\n")
    }
}
