import Foundation

/// 说明：固定多用户 AI 网关访问地址常量。
/// 作用：与局域网转发端口保持一致，开箱即连无需命令行参数注入。
let kDefaultGatewayURL = "http://192.168.102.12:8889"

/// 说明：网关 /health 接口解析结果结构。
/// 作用：提供实际可连代理主机、端口、CA 下载路径与鉴权标志。
struct GatewayHealthInfo {
    /// 说明：解析并替换通配地址后的实际代理主机名或 IP。
    /// 作用：用于生成 HTTP_PROXY、HTTPS_PROXY 与 TCP 连通性探测。
    let proxyHost: String
    /// 说明：网关实际监听的代理端口号。
    /// 作用：避免写死 8888，按 /health 返回动态适配。
    let proxyPort: UInt16
    /// 说明：网关 CA 证书相对下载路径。
    /// 作用：默认 /api/proxy/ca.crt，支持跟随服务端配置变化。
    let caCertDownloadPath: String
    /// 说明：网关是否要求强制代理认证。
    /// 作用：辅助诊断展示代理鉴权策略。
    let authRequired: Bool
    /// 说明：当前网关 URL 的主机名。
    /// 作用：用于写入 NO_PROXY 避免局域网网关流量回环。
    let gatewayHost: String
}

/// 说明：拉取到的 Codex 账号摘要结构。
/// 作用：在配置完成弹窗中展示实际下发凭证对应的账号信息。
struct CodexAccountSummary {
    /// 说明：网关侧账号展示名称。
    /// 作用：便于用户核对当前绑定的 Codex 账号。
    let name: String
    /// 说明：账号关联邮箱。
    /// 作用：在配置报告中清晰呈现归属账号。
    let email: String
    /// 说明：订阅档位（如 plus / pro / team）。
    /// 作用：展示账号套餐信息。
    let subscriptionTier: String
}

/// 说明：/api/codex/client-auth 接口拉取结果结构。
/// 作用：同时返回账号摘要与可直接写入 auth.json 的 UTF-8 原文。
struct CodexClientAuthPayload {
    /// 说明：本次下发对应的 Codex 账号摘要。
    /// 作用：供结果报告展示。
    let account: CodexAccountSummary
    /// 说明：已序列化为标准无 BOM UTF-8 + LF 的 auth.json 原文。
    /// 作用：原样写入 ~/.codex/auth.json。
    let authJsonRaw: String
}

/// 说明：网关网络与接口错误枚举。
/// 作用：统一向上层反馈可读的中文报错信息。
enum GatewayClientError: LocalizedError {
    /// 说明：URL 无效或网关不可达错误。
    /// 作用：提示用户检查局域网连通性或服务状态。
    case network(String)
    /// 说明：服务端返回非 200 状态码与结构化错误。
    /// 作用：精确展示 401/404/502 等业务错误码与中文原因。
    case server(statusCode: Int, code: String, message: String)
    /// 说明：响应数据不是预期 JSON 或缺少关键字段。
    /// 作用：防止损坏或空数据写入本地 .codex 目录。
    case invalidResponse(String)

    /// 说明：本地化中文错误描述属性。
    /// 作用：直接展示在网页结果弹窗中。
    var errorDescription: String? {
        switch self {
        case .network(let msg):
            return msg
        case .server(_, let code, let msg):
            return code.isEmpty ? msg : "\(msg)（\(code)）"
        case .invalidResponse(let msg):
            return msg
        }
    }
}

/// 说明：绕过 macOS 旧系统代理的网关 HTTP 客户端类。
/// 作用：直连请求 /health、/api/proxy/ca.crt、/api/auth/me 与 /api/codex/client-auth。
final class GatewayHttpClient {
    /// 说明：禁用系统代理且不持久化缓存的会话配置。
    /// 作用：避免本机残留代理配置干扰网关健康检查、CA 下载与凭证拉取。
    private let session: URLSession

    /// 说明：初始化禁用系统代理的 URLSession 实例。
    /// 作用：确保所有网关请求均直连局域网目标地址。
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    /// 说明：解析并规范化代理监听主机，将通配地址自动替换为网关主机名。
    /// 作用：处理 /health 返回 0.0.0.0 或 :: 时客户端无法直接连接的问题。
    static func resolveProxyHost(rawHost: String, gatewayHost: String) -> String {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "0.0.0.0" || trimmed == "::" || trimmed == "[::]" {
            return gatewayHost
        }
        return trimmed
    }

    /// 说明：请求网关 /health 接口并解析代理地址与 CA 路径。
    /// 作用：确认服务在线并动态读取实际监听端口。
    func checkHealth(gatewayURL: String) throws -> GatewayHealthInfo {
        guard let base = URL(string: gatewayURL), let gatewayHost = base.host, !gatewayHost.isEmpty else {
            throw GatewayClientError.network("网关地址格式无效：\(gatewayURL)")
        }
        let target = try makeEndpointURL(baseURL: gatewayURL, path: "/health")
        let (status, data) = try performGET(url: target, sessionCookie: nil)
        guard status == 200 else {
            throw parseServerError(statusCode: status, data: data, fallback: "网关健康检查失败（HTTP \(status)）")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxy = root["proxy"] as? [String: Any] else {
            throw GatewayClientError.invalidResponse("网关 /health 返回缺少 proxy 字段。")
        }

        let rawHost = (proxy["host"] as? String) ?? ""
        var portNum = (proxy["port"] as? NSNumber)?.intValue ?? 0
        if portNum <= 0, let listen = proxy["listenAddress"] as? String,
           let colonIdx = listen.lastIndex(of: ":") {
            let portPart = String(listen[listen.index(after: colonIdx)...])
            portNum = Int(portPart) ?? 0
        }
        guard portNum > 0 && portNum <= 65535 else {
            throw GatewayClientError.invalidResponse("网关 /health 未返回有效的代理端口号。")
        }
        let caPathRaw = ((proxy["caCertDownloadPath"] as? String) ?? "/api/proxy/ca.crt")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let caPath = caPathRaw.isEmpty ? "/api/proxy/ca.crt" : caPathRaw
        let authRequired = (proxy["authRequired"] as? Bool) ?? false
        let resolvedHost = Self.resolveProxyHost(rawHost: rawHost, gatewayHost: gatewayHost)

        return GatewayHealthInfo(
            proxyHost: resolvedHost,
            proxyPort: UInt16(portNum),
            caCertDownloadPath: caPath,
            authRequired: authRequired,
            gatewayHost: gatewayHost
        )
    }

    /// 说明：绕过系统代理下载网关 CA 证书 PEM 原文。
    /// 作用：供 CertBundleBuilder 校验并与 macOS 系统根证书合并。
    func downloadCaCert(gatewayURL: String, caPath: String) throws -> String {
        let target = try makeEndpointURL(baseURL: gatewayURL, path: caPath)
        let (status, data) = try performGET(url: target, sessionCookie: nil)
        guard status == 200 else {
            throw parseServerError(statusCode: status, data: data, fallback: "下载网关 CA 证书失败（HTTP \(status)）")
        }
        guard let pem = String(data: data, encoding: .utf8), !pem.isEmpty else {
            throw GatewayClientError.invalidResponse("下载到的网关 CA 证书内容为空或编码无效。")
        }
        return pem
    }

    /// 说明：携带登录会话 Cookie 查询当前登录用户名（GET /api/auth/me）。
    /// 作用：用于重启免登后预填网页密码补输弹窗的用户名。
    func fetchCurrentUser(gatewayURL: String, sessionCookie: String) throws -> String {
        let target = try makeEndpointURL(baseURL: gatewayURL, path: "/api/auth/me")
        let (status, data) = try performGET(url: target, sessionCookie: sessionCookie)
        guard status == 200 else {
            throw parseServerError(statusCode: status, data: data, fallback: "获取当前登录用户失败，请重新登录。")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let username = payload["username"] as? String, !username.isEmpty else {
            throw GatewayClientError.invalidResponse("接口 /api/auth/me 未返回有效用户名。")
        }
        return username
    }

    /// 说明：携带登录会话 Cookie 拉取当前用户名下可用 Codex 账号的托管 auth.json。
    /// 作用：避免 Codex 客户端启动因本地凭证校验失败跳回 OpenAI 登录页。
    func fetchCodexClientAuth(gatewayURL: String, sessionCookie: String) throws -> CodexClientAuthPayload {
        let target = try makeEndpointURL(baseURL: gatewayURL, path: "/api/codex/client-auth")
        let (status, data) = try performGET(url: target, sessionCookie: sessionCookie)
        guard status == 200 else {
            throw parseServerError(
                statusCode: status,
                data: data,
                fallback: "拉取 Codex 认证信息失败（HTTP \(status)）"
            )
        }
        return try Self.parseClientAuthResponse(data: data)
    }

    /// 说明：解析 /api/codex/client-auth 成功响应 JSON 并提取账号摘要与 authJson 原文。
    /// 作用：抽成静态纯方法便于离线单元测试直接校验序列化格式。
    static func parseClientAuthResponse(data: Data) throws -> CodexClientAuthPayload {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let authObj = payload["authJson"] as? [String: Any] else {
            throw GatewayClientError.invalidResponse("接口 /api/codex/client-auth 返回缺少 data.authJson。")
        }
        let accountObj = (payload["account"] as? [String: Any]) ?? [:]
        let summary = CodexAccountSummary(
            name: (accountObj["name"] as? String) ?? "",
            email: (accountObj["email"] as? String) ?? "",
            subscriptionTier: (accountObj["subscriptionTier"] as? String) ?? ""
        )
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let serialized = try JSONSerialization.data(withJSONObject: authObj, options: options)
        guard var jsonStr = String(data: serialized, encoding: .utf8) else {
            throw GatewayClientError.invalidResponse("无法将 authJson 编码为 UTF-8。")
        }
        jsonStr = jsonStr.replacingOccurrences(of: "\r\n", with: "\n")
        if !jsonStr.hasSuffix("\n") {
            jsonStr.append("\n")
        }
        return CodexClientAuthPayload(account: summary, authJsonRaw: jsonStr)
    }

    /// 说明：拼接网关基础地址与相对路径生成完整请求 URL。
    /// 作用：统一去除多余斜杠并校验 URL 合法性。
    private func makeEndpointURL(baseURL: String, path: String) throws -> URL {
        let trimmedBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: trimmedBase + normalizedPath) else {
            throw GatewayClientError.network("无法构造网关请求地址：\(trimmedBase + normalizedPath)")
        }
        return url
    }

    /// 说明：执行单次同步直连 HTTP GET 请求（需在后台线程调用）。
    /// 作用：复用无代理 URLSession 并可选携带 ai_gateway_session Cookie。
    private func performGET(url: URL, sessionCookie: String?) throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let cookie = sessionCookie, !cookie.isEmpty {
            request.setValue("ai_gateway_session=\(cookie)", forHTTPHeaderField: "Cookie")
        }

        let semaphore = DispatchSemaphore(value: 0)
        var capturedData: Data?
        var capturedResponse: URLResponse?
        var capturedError: Error?

        let task = session.dataTask(with: request) { data, response, error in
            capturedData = data
            capturedResponse = response
            capturedError = error
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()

        if let err = capturedError {
            throw GatewayClientError.network("无法连接网关（\(url.absoluteString)）：\(err.localizedDescription)")
        }
        guard let http = capturedResponse as? HTTPURLResponse else {
            throw GatewayClientError.network("网关未返回有效 HTTP 响应。")
        }
        return (http.statusCode, capturedData ?? Data())
    }

    /// 说明：解析网关统一错误体 { error: { code, message } }。
    /// 作用：将 401/404/502 等服务端中文提示准确透传给界面。
    private func parseServerError(statusCode: Int, data: Data, fallback: String) -> GatewayClientError {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any] {
            let code = (err["code"] as? String) ?? ""
            let message = (err["message"] as? String) ?? fallback
            return .server(statusCode: statusCode, code: code, message: message)
        }
        return .server(statusCode: statusCode, code: "", message: fallback)
    }
}
