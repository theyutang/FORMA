import Foundation
import Security

public struct RuntimeSignatureInfo: Sendable, Equatable {
    public let bundlePath: String
    public let summary: String
    public let isAdHocSigned: Bool

    public init(bundlePath: String, summary: String, isAdHocSigned: Bool) {
        self.bundlePath = bundlePath
        self.summary = summary
        self.isAdHocSigned = isAdHocSigned
    }
}

public enum CodeSignatureInspector {
    public static let current: RuntimeSignatureInfo = inspectCurrentProcess()

    public static func inspectCurrentProcess() -> RuntimeSignatureInfo {
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        let rawBundlePath = bundleURL.path
        let displayPath: String
        if rawBundlePath.hasSuffix(".app") {
            displayPath = rawBundlePath
        } else {
            displayPath = Bundle.main.executableURL?.standardizedFileURL.path
                ?? ProcessInfo.processInfo.arguments.first
                ?? rawBundlePath
        }

        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess,
              let selfCode
        else {
            return RuntimeSignatureInfo(
                bundlePath: displayPath,
                summary: "无法读取进程代码签名",
                isAdHocSigned: true
            )
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess,
              let staticCode
        else {
            return RuntimeSignatureInfo(
                bundlePath: displayPath,
                summary: "无法读取静态签名实体",
                isAdHocSigned: true
            )
        }

        var rawInfo: CFDictionary?
        let signingFlags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(staticCode, signingFlags, &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any]
        else {
            return RuntimeSignatureInfo(
                bundlePath: displayPath,
                summary: "未签名（裸二进制运行）",
                isAdHocSigned: true
            )
        }

        let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let adhocMask = SecCodeSignatureFlags.adhoc.rawValue
        let isAdHoc = (codeFlags & adhocMask) != 0

        let cdHashHex = shortCDHash(from: info[kSecCodeInfoUnique as String] as? Data)

        if isAdHoc {
            let hashTag = cdHashHex.map { " · cdhash \($0)" } ?? ""
            return RuntimeSignatureInfo(
                bundlePath: displayPath,
                summary: "Ad-hoc 临时签名\(hashTag)（重编后旧权限会失效）",
                isAdHocSigned: true
            )
        }

        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leafCert = certs.first {
            var cfName: CFString?
            SecCertificateCopyCommonName(leafCert, &cfName)
            let commonName = (cfName as String?) ?? "已签名证书"
            let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
            let teamSuffix = teamID.map { " (\($0))" } ?? ""
            return RuntimeSignatureInfo(
                bundlePath: displayPath,
                summary: "固定证书：\(commonName)\(teamSuffix)（重编保留权限）",
                isAdHocSigned: false
            )
        }

        return RuntimeSignatureInfo(
            bundlePath: displayPath,
            summary: "未检测到有效开发者证书",
            isAdHocSigned: true
        )
    }

    private static func shortCDHash(from data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        return data.prefix(5).map { String(format: "%02x", $0) }.joined()
    }
}
