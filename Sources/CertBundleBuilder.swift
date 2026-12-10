import CryptoKit
import Foundation
import Security

/// 说明：macOS 网关 CA 校验与系统根证书合并结果结构。
/// 作用：向编排层和结果弹窗返回生成路径、指纹及证书统计信息。
struct CertBundleResult {
    /// 说明：网关独立 CA 文件路径（~/.codex/ai-count-tools-ca.crt）。
    /// 作用：便于排障时单独核对网关 CA。
    let caCertPath: String
    /// 说明：合并后的根证书包路径（~/.codex/gateway-ca-bundle.pem）。
    /// 作用：写入 ~/.codex/.env 的 SSL_CERT_FILE。
    let bundlePath: String
    /// 说明：网关 CA 的大写十六进制 SHA-1 指纹。
    /// 作用：用于去重判断与报告展示。
    let gatewayCaFingerprint: String
    /// 说明：从 macOS 系统根证书锚点读取到的有效去重证书数。
    /// 作用：向用户反馈证书包构建概况。
    let systemCertCount: Int
    /// 说明：系统根证书库是否已包含同指纹网关 CA。
    /// 作用：避免重复追加相同证书。
    let gatewayCaAlreadyInSystem: Bool
    /// 说明：最终写入合并证书包的总证书数。
    /// 作用：供报告展示与单元测试断言。
    let totalCertCount: Int
}

/// 说明：网关 CA 校验与 macOS 根证书包构建器类。
/// 作用：不弹密码框、无需管理员权限，只读导出系统根证书并与网关 CA 合并为无 BOM UTF-8 + LF 文件。
final class CertBundleBuilder {
    /// 说明：返回默认 Codex 目录路径（$HOME/.codex）。
    /// 作用：未传入自定义测试目录时使用用户主目录。
    static func defaultCodexDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    /// 说明：计算证书 DER 字节的大写十六进制 SHA-1 指纹。
    /// 作用：作为系统根证书与网关 CA 的唯一去重键。
    static func sha1Hex(for derData: Data) -> String {
        let digest = Insecure.SHA1.hash(data: derData)
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// 说明：将证书 DER 字节编码为标准 64 列折行、LF 换行的 PEM 字符串。
    /// 作用：保证输出的证书包兼容 OpenSSL、Node.js 与 Rust TLS 栈。
    static func encodePEM(derData: Data) -> String {
        let b64 = derData.base64EncodedString()
        var lines: [String] = ["-----BEGIN CERTIFICATE-----"]
        var index = b64.startIndex
        while index < b64.endIndex {
            let next = b64.index(index, offsetBy: 64, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[index..<next]))
            index = next
        }
        lines.append("-----END CERTIFICATE-----")
        return lines.joined(separator: "\n")
    }

    /// 说明：校验网关 CA PEM、保存独立 CA 并与 macOS 系统根证书去重合并输出。
    /// 作用：生成 ai-count-tools-ca.crt 与 gateway-ca-bundle.pem，支持自定义目录便于离线单测。
    func build(gatewayCaPEM: String, codexDir: URL? = nil) throws -> CertBundleResult {
        let derData = try extractAndValidateSingleCertificateDER(from: gatewayCaPEM)
        let gatewayFingerprint = Self.sha1Hex(for: derData)
        let normalizedGatewayPEM = Self.encodePEM(derData: derData) + "\n"

        let targetDir = codexDir ?? Self.defaultCodexDir()
        try FileManager.default.createDirectory(
            at: targetDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let caURL = targetDir.appendingPathComponent("ai-count-tools-ca.crt")
        try atomicWriteUTF8(normalizedGatewayPEM, to: caURL, posixPermissions: 0o644)

        let systemCerts = loadMacOSSystemRootCertificatesDER()
        var seenFingerprints = Set<String>()
        var pemBlocks: [String] = []
        var gatewayInSystem = false

        for certDER in systemCerts {
            let fp = Self.sha1Hex(for: certDER)
            if seenFingerprints.contains(fp) {
                continue
            }
            seenFingerprints.insert(fp)
            if fp == gatewayFingerprint {
                gatewayInSystem = true
            }
            pemBlocks.append(Self.encodePEM(derData: certDER))
        }

        let systemCount = pemBlocks.count
        if !gatewayInSystem {
            pemBlocks.append(Self.encodePEM(derData: derData))
        }

        let bundleText = pemBlocks.joined(separator: "\n") + "\n"
        let bundleURL = targetDir.appendingPathComponent("gateway-ca-bundle.pem")
        try atomicWriteUTF8(bundleText, to: bundleURL, posixPermissions: 0o644)

        return CertBundleResult(
            caCertPath: caURL.path,
            bundlePath: bundleURL.path,
            gatewayCaFingerprint: gatewayFingerprint,
            systemCertCount: systemCount,
            gatewayCaAlreadyInSystem: gatewayInSystem,
            totalCertCount: pemBlocks.count
        )
    }

    /// 说明：校验并解码单个 PEM 证书块为 X.509 DER 字节。
    /// 作用：使用 Apple Security 框架拦截非 PEM 或损坏证书内容。
    private func extractAndValidateSingleCertificateDER(from pem: String) throws -> Data {
        let normalized = pem.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let beginMarker = "-----BEGIN CERTIFICATE-----"
        let endMarker = "-----END CERTIFICATE-----"
        guard let startRange = normalized.range(of: beginMarker),
              let endRange = normalized.range(of: endMarker, range: startRange.upperBound..<normalized.endIndex) else {
            throw GatewayClientError.invalidResponse("网关返回的 CA 内容不是有效的 PEM 证书格式。")
        }
        let body = normalized[startRange.upperBound..<endRange.lowerBound]
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let der = Data(base64Encoded: body), !der.isEmpty else {
            throw GatewayClientError.invalidResponse("网关 CA 证书 Base64 解码失败。")
        }
        guard SecCertificateCreateWithData(nil, der as CFData) != nil else {
            throw GatewayClientError.invalidResponse("网关 CA 证书 X.509 结构校验失败。")
        }
        return der
    }

    /// 说明：通过 SecTrustCopyAnchorCertificates 只读读取 macOS 系统受信任根证书。
    /// 作用：无需管理员权限也不触发钥匙串弹窗，直接获取原生系统根证书集合。
    private func loadMacOSSystemRootCertificatesDER() -> [Data] {
        var anchorsRef: CFArray?
        let status = SecTrustCopyAnchorCertificates(&anchorsRef)
        guard status == errSecSuccess, let certs = anchorsRef as? [SecCertificate] else {
            return []
        }
        return certs.map { SecCertificateCopyData($0) as Data }
    }

    /// 说明：以无 BOM UTF-8 + LF 原子写入目标文件并设置 POSIX 权限。
    /// 作用：防止中途写坏证书文件并避免引入 UTF-8 BOM。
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
