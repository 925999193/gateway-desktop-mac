import Foundation

/// 说明：macOS 离线单元测试执行器（在临时目录运行，绝不触碰用户真实 ~/.codex）。
/// 作用：供 GitHub Actions 云端 Mac 流水线自动验证核心业务逻辑与边界条件。
@main
struct CodexConfigTests {
    /// 说明：断言条件为真，失败时打印原因并以非零状态退出。
    /// 作用：零外部依赖实现清晰的自动化断言。
    static func assertTrue(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("[FAIL] \(message)\n", stderr)
            exit(1)
        }
    }

    /// 说明：校验文件数据不含 UTF-8 BOM 且仅使用 LF 换行。
    /// 作用：严格守住 .env、auth.json 与证书包的编码约束。
    static func assertNoBomAndLF(_ url: URL, label: String) throws {
        let data = try Data(contentsOf: url)
        let hasBom = data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF
        assertTrue(!hasBom, "\(label) 不应包含 UTF-8 BOM")
        assertTrue(!data.contains(0x0D), "\(label) 不应包含 CR (\\r) 换行")
    }

    /// 说明：使用 macOS 自带 openssl 生成一张临时自签 CA 证书供离线测试。
    /// 作用：真实走通 SecCertificate 校验、SHA-1 去重与系统根合并逻辑。
    static func generateTestCaPEM(in tempDir: URL) throws -> String {
        let keyURL = tempDir.appendingPathComponent("test-ca.key")
        let certURL = tempDir.appendingPathComponent("test-ca.crt")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        proc.arguments = [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyURL.path,
            "-out", certURL.path,
            "-days", "7",
            "-subj", "/CN=AI-Gateway-Test-CA"
        ]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        assertTrue(proc.terminationStatus == 0, "openssl 生成测试 CA 失败")
        return try String(contentsOf: certURL, encoding: .utf8)
    }

    /// 说明：测试主入口，依次执行全部 6 组核心用例并在结束后清理临时目录。
    /// 作用：在打包 .dmg 前拦截任何逻辑回归。
    static func main() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gw-mac-test-\(UUID().uuidString)", isDirectory: true)
        let codexDir = tempRoot.appendingPathComponent("codex with space", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // 1. 代理通配地址替换与 URL 编码
        assertTrue(
            GatewayHttpClient.resolveProxyHost(rawHost: "0.0.0.0", gatewayHost: "192.168.102.12") == "192.168.102.12",
            "0.0.0.0 应替换为网关主机"
        )
        assertTrue(
            GatewayHttpClient.resolveProxyHost(rawHost: "::", gatewayHost: "192.168.102.12") == "192.168.102.12",
            ":: 应替换为网关主机"
        )
        assertTrue(
            GatewayHttpClient.resolveProxyHost(rawHost: "10.0.0.8", gatewayHost: "192.168.102.12") == "10.0.0.8",
            "显式代理主机不应被覆盖"
        )
        assertTrue(
            CodexConfigManager.urlEncodeComponent("a@b:c/d?e#f%g h") == "a%40b%3Ac%2Fd%3Fe%23f%25g%20h",
            "URL 编码结果不符合 RFC 3986"
        )

        // 2. /api/codex/client-auth JSON 解析
        let sampleResp = """
        {
          "data": {
            "account": { "name": "main", "email": "u@example.com", "subscriptionTier": "plus" },
            "authJson": {
              "auth_mode": "chatgpt",
              "OPENAI_API_KEY": null,
              "tokens": { "id_token": "id1", "access_token": "at1", "refresh_token": "rt_gateway_managed", "account_id": "acc1" },
              "last_refresh": "2026-12-10T03:20:00.000Z"
            }
          }
        }
        """
        let parsedAuth = try GatewayHttpClient.parseClientAuthResponse(data: Data(sampleResp.utf8))
        assertTrue(parsedAuth.account.email == "u@example.com", "账号邮箱解析失败")
        assertTrue(parsedAuth.authJsonRaw.contains("\"OPENAI_API_KEY\" : null") || parsedAuth.authJsonRaw.contains("\"OPENAI_API_KEY\": null"), "OPENAI_API_KEY null 应保留")
        assertTrue(parsedAuth.authJsonRaw.contains("rt_gateway_managed"), "refresh_token 占位值应保留")

        // 3. 证书校验与 macOS 系统根合并去重
        let testPEM = try generateTestCaPEM(in: tempRoot)
        let certRes = try CertBundleBuilder().build(gatewayCaPEM: testPEM, codexDir: codexDir)
        assertTrue(certRes.systemCertCount >= 10, "macOS 系统根证书数异常偏少：\(certRes.systemCertCount)")
        assertTrue(certRes.totalCertCount == certRes.systemCertCount + 1, "未追加测试网关 CA")
        try assertNoBomAndLF(URL(fileURLWithPath: certRes.caCertPath), label: "ai-count-tools-ca.crt")
        try assertNoBomAndLF(URL(fileURLWithPath: certRes.bundlePath), label: "gateway-ca-bundle.pem")

        // 4. .env 与 auth.json 备份、去重、自定义行保留与权限检查
        let origEnv = "# keep comment\nCUSTOM_FLAG=hello\nexport http_proxy=http://old:1\nHTTPS_PROXY=http://old:2\n"
        try origEnv.write(to: codexDir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let origUserAuth = "{\"auth_mode\":\"chatgpt\",\"tokens\":{\"refresh_token\":\"rt_user_real\"}}\n"
        try origUserAuth.write(to: codexDir.appendingPathComponent("auth.json"), atomically: true, encoding: .utf8)

        let mgr = CodexConfigManager()
        let plan = CodexFileWritePlan(
            codexDir: codexDir,
            authJsonRaw: parsedAuth.authJsonRaw,
            proxyHost: "192.168.102.12",
            proxyPort: 8888,
            gatewayHost: "192.168.102.12",
            username: "admin",
            password: "p@ss:1",
            caBundlePath: certRes.bundlePath
        )
        let writeOut = try mgr.applyCodexFiles(plan: plan)
        assertTrue(writeOut.envBackedUp && writeOut.authJsonBackedUp, "原有 .env 和非托管 auth.json 必须生成 .bak")
        try assertNoBomAndLF(URL(fileURLWithPath: writeOut.envPath), label: ".env")
        try assertNoBomAndLF(URL(fileURLWithPath: writeOut.authJsonPath), label: "auth.json")
        let nextEnv = try String(contentsOfFile: writeOut.envPath, encoding: .utf8)
        assertTrue(nextEnv.contains("CUSTOM_FLAG=hello"), "自定义行应保留")
        assertTrue(nextEnv.contains("HTTP_PROXY=http://admin:p%40ss%3A1@192.168.102.12:8888"), "代理账密编码不正确")
        assertTrue(nextEnv.contains("NO_PROXY=localhost,127.0.0.1,::1,192.168.102.12"), "NO_PROXY 应包含网关主机")
        assertTrue(nextEnv.contains("SSL_CERT_FILE=\"\(certRes.bundlePath)\""), "含空格路径的 SSL_CERT_FILE 应带双引号")
        assertTrue(!nextEnv.contains("CODEX_"), "禁止写入 CODEX_ 前缀变量")
        assertTrue(!nextEnv.contains("http://old:1"), "旧小写 export 代理键应被移除")

        // 5. 清理代理：移除受管键并删除托管 auth.json，不删原生 auth.json
        let clearRes = mgr.clearGatewayCredentials(codexDir: codexDir)
        assertTrue(clearRes.ok && clearRes.envModified && clearRes.removedEnvCount == 4 && clearRes.authJsonDeleted, "清理托管凭证结果异常")
        let envAfterClear = try String(contentsOfFile: writeOut.envPath, encoding: .utf8)
        assertTrue(envAfterClear.contains("CUSTOM_FLAG=hello") && !envAfterClear.contains("HTTP_PROXY="), "清理后应保留自定义行且清空代理键")
        try origUserAuth.write(to: codexDir.appendingPathComponent("auth.json"), atomically: true, encoding: .utf8)
        let clearPreserved = mgr.clearGatewayCredentials(codexDir: codexDir)
        assertTrue(clearPreserved.ok && !clearPreserved.authJsonDeleted && clearPreserved.authJsonPreserved, "原生非托管 auth.json 不应被误删")

        // 6. config.toml 与环境变量只读冲突检测（不改文件）
        let tomlText = "# openai_base_url = \"https://ignored\"\nopenai_base_url = \"https://custom.api/v1\"\nmodel_provider = \"my_provider\" # inline\n"
        try tomlText.write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let tomlConflicts = CodexDiagnostics.scanConfigTomlConflicts(in: codexDir)
        assertTrue(tomlConflicts.count == 2, "应识别 2 处未注释 config.toml 冲突，实际 \(tomlConflicts.count)")
        let envConflicts = CodexDiagnostics.scanEnvironmentConflicts(
            processEnv: ["HTTP_PROXY": "http://u:secret@1.2.3.4:8080", "UNRELATED": "1"],
            homeDir: tempRoot
        )
        assertTrue(envConflicts.count == 1 && !envConflicts[0].contains("secret"), "环境变量冲突应对密码脱敏")

        print("ALL_TESTS_PASSED")
    }
}
