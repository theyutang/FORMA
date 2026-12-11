import CryptoKit
import Darwin
import FormaThermal
import Foundation
import ObjectiveC.runtime
import Security
import os

public struct CodeSignatureIdentitySnapshot: Sendable, Equatable {
    public let bundleIdentifier: String?
    public let teamIdentifier: String?
    public let isAdHocSigned: Bool
    public let isHardenedRuntime: Bool
    public let isSignatureValid: Bool
    public let passesAppleAnchorRequirement: Bool
    public let leafCertificateSHA256Hex: String?
    public let hasGetTaskAllow: Bool
    public let hasDisableLibraryValidation: Bool
    public let hasAllowDyldEnvironmentVariables: Bool

    public init(
        bundleIdentifier: String?,
        teamIdentifier: String?,
        isAdHocSigned: Bool,
        isHardenedRuntime: Bool = true,
        isSignatureValid: Bool,
        passesAppleAnchorRequirement: Bool,
        leafCertificateSHA256Hex: String?,
        hasGetTaskAllow: Bool = false,
        hasDisableLibraryValidation: Bool = false,
        hasAllowDyldEnvironmentVariables: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.isAdHocSigned = isAdHocSigned
        self.isHardenedRuntime = isHardenedRuntime
        self.isSignatureValid = isSignatureValid
        self.passesAppleAnchorRequirement = passesAppleAnchorRequirement
        self.leafCertificateSHA256Hex = leafCertificateSHA256Hex
        self.hasGetTaskAllow = hasGetTaskAllow
        self.hasDisableLibraryValidation = hasDisableLibraryValidation
        self.hasAllowDyldEnvironmentVariables = hasAllowDyldEnvironmentVariables
    }
}

public enum CallerAuthorizationDecision: Sendable, Equatable {
    case authorized
    case rejected(reason: String)
    /// Running helper binary was superseded on disk by a valid same-signer upgrade;
    /// daemon should exit cleanly so launchd spawns the updated binary on the next XPC reconnect.
    case staleHelperNeedsReload(reason: String)

    public var isAuthorized: Bool {
        if case .authorized = self {
            return true
        }
        return false
    }

    public var requiresHelperReload: Bool {
        if case .staleHelperNeedsReload = self {
            return true
        }
        return false
    }
}

public protocol XPCConnectionAuthorizing: Sendable {
    func authorize(connection: NSXPCConnection) -> CallerAuthorizationDecision
}

public struct ThermalHelperCallerVerifier: XPCConnectionAuthorizing, Sendable {
    private static let logger = Logger(subsystem: "com.forma.thermal-helper", category: "Auth")
    private static let adhocSignatureFlag: UInt32 = 0x0000_0002       // kSecCodeSignatureAdhoc
    private static let hardenedRuntimeFlag: UInt32 = 0x0001_0000      // kSecCodeSignatureRuntime
    private static let strictValidationFlag: UInt32 = UInt32(kSecCSStrictValidate)

    private static let entitlementGetTaskAllow = "com.apple.security.get-task-allow"
    private static let entitlementDisableLibraryValidation = "com.apple.security.cs.disable-library-validation"
    private static let entitlementAllowDyldEnvVars = "com.apple.security.cs.allow-dyld-environment-variables"

    public let requiredClientBundleID: String
    private let helperSelfSnapshotProvider: @Sendable () -> CodeSignatureIdentitySnapshot?
    private let diskHelperSnapshotProvider: @Sendable () -> CodeSignatureIdentitySnapshot?
    private let bootHelperSnapshot: CodeSignatureIdentitySnapshot?

    public init(
        requiredClientBundleID: String = ThermalHelperConstants.authorizedClientBundleID,
        helperSelfSnapshotProvider: @escaping @Sendable () -> CodeSignatureIdentitySnapshot? = {
            Self.inspectSelfCodeSignature()
        },
        diskHelperSnapshotProvider: @escaping @Sendable () -> CodeSignatureIdentitySnapshot? = {
            Self.inspectDiskExecutableCodeSignature()
        }
    ) {
        self.requiredClientBundleID = requiredClientBundleID
        self.helperSelfSnapshotProvider = helperSelfSnapshotProvider
        self.diskHelperSnapshotProvider = diskHelperSnapshotProvider
        let initial = helperSelfSnapshotProvider()
        self.bootHelperSnapshot = (initial?.isSignatureValid == true && initial?.isAdHocSigned == false) ? initial : nil
    }

    public func authorize(connection: NSXPCConnection) -> CallerAuthorizationDecision {
        guard let token = Self.extractAuditToken(from: connection) else {
            Self.logger.error("Rejected XPC caller: failed to extract kernel auditToken from NSXPCConnection")
            return .rejected(reason: "无法提取调用方内核 auditToken")
        }

        let helperIdentity = helperSelfSnapshotProvider()

        // Detect valid same-signer on-disk binary upgrade (app bundle replaced while helper daemon stayed resident)
        if helperIdentity == nil || helperIdentity?.isSignatureValid == false {
            if let boot = bootHelperSnapshot,
               let onDisk = diskHelperSnapshotProvider(),
               Self.isValidSameSignerUpgrade(runningAtBoot: boot, onDiskReplacement: onDisk) {
                Self.logger.info("Detected valid same-signer Helper upgrade on disk; requesting clean daemon reload")
                return .staleHelperNeedsReload(reason: "检测到同源签名的新版特权助手已部署，正在自动重启以加载新版")
            }
        }

        guard let callerIdentity = Self.inspectGuestCodeSignature(
            auditToken: token,
            expectedBundleID: requiredClientBundleID,
            expectedTeamID: helperIdentity?.teamIdentifier
        ) else {
            Self.logger.error("Rejected XPC caller (pid=\(connection.processIdentifier)): invalid or unsigned SecCode")
            return .rejected(reason: "调用方进程未签名或代码签名校验失败")
        }

        let decision = Self.evaluatePolicy(
            caller: callerIdentity,
            helperSelf: helperIdentity,
            requiredClientBundleID: requiredClientBundleID
        )
        if case let .rejected(reason) = decision {
            Self.logger.error(
                "Rejected XPC caller (pid=\(connection.processIdentifier), id=\(callerIdentity.bundleIdentifier ?? "nil", privacy: .public)): \(reason, privacy: .public)"
            )
        }
        return decision
    }

    /// Confirms an on-disk replacement binary is strictly valid, hardened, and signed by the exact same Team/certificate.
    public static func isValidSameSignerUpgrade(
        runningAtBoot: CodeSignatureIdentitySnapshot,
        onDiskReplacement: CodeSignatureIdentitySnapshot
    ) -> Bool {
        guard runningAtBoot.isSignatureValid,
              !runningAtBoot.isAdHocSigned,
              onDiskReplacement.isSignatureValid,
              !onDiskReplacement.isAdHocSigned,
              onDiskReplacement.isHardenedRuntime,
              !onDiskReplacement.hasDisableLibraryValidation,
              !onDiskReplacement.hasAllowDyldEnvironmentVariables,
              (runningAtBoot.hasGetTaskAllow || !onDiskReplacement.hasGetTaskAllow),
              let bootID = runningAtBoot.bundleIdentifier,
              onDiskReplacement.bundleIdentifier == bootID
        else {
            return false
        }

        if let bootTeam = runningAtBoot.teamIdentifier, !bootTeam.isEmpty {
            return onDiskReplacement.teamIdentifier == bootTeam && onDiskReplacement.passesAppleAnchorRequirement
        }

        guard let bootLeaf = runningAtBoot.leafCertificateSHA256Hex, !bootLeaf.isEmpty else {
            return false
        }
        return onDiskReplacement.leafCertificateSHA256Hex == bootLeaf
    }

    /// Pure deterministic policy evaluator enforcing Hardened Runtime, DYLD/debugger anti-injection, and same-signer trust.
    public static func evaluatePolicy(
        caller: CodeSignatureIdentitySnapshot,
        helperSelf: CodeSignatureIdentitySnapshot?,
        requiredClientBundleID: String = ThermalHelperConstants.authorizedClientBundleID
    ) -> CallerAuthorizationDecision {
        guard caller.isSignatureValid else {
            return .rejected(reason: "调用方代码签名无效或未通过严格完整性校验 (kSecCSStrictValidate)")
        }
        guard !caller.isAdHocSigned else {
            return .rejected(reason: "拒绝 ad-hoc (-) 签名的调用方连接")
        }
        guard caller.isHardenedRuntime else {
            return .rejected(reason: "拒绝未开启 Hardened Runtime (0x10000) 的调用方进程")
        }
        guard caller.bundleIdentifier == requiredClientBundleID else {
            return .rejected(
                reason: "调用方 Bundle ID (\(caller.bundleIdentifier ?? "nil")) 不匹配授权宿主 \(requiredClientBundleID)"
            )
        }

        // Always forbid DYLD / library-validation weakening entitlements on any XPC caller
        guard !caller.hasDisableLibraryValidation else {
            return .rejected(reason: "拒绝携带 disable-library-validation 权限的调用方，防止第三方 dylib 注入提权")
        }
        guard !caller.hasAllowDyldEnvironmentVariables else {
            return .rejected(reason: "拒绝携带 allow-dyld-environment-variables 权限的调用方，防止 DYLD 环境变量注入提权")
        }

        guard let helperSelf, helperSelf.isSignatureValid, !helperSelf.isAdHocSigned else {
            return .rejected(reason: "Helper 自身签名状态无效，拒绝建立特权会话")
        }

        // When Helper runs in non-debug / Release mode (no get-task-allow), strictly reject debuggable callers
        if !helperSelf.hasGetTaskAllow && caller.hasGetTaskAllow {
            return .rejected(reason: "非调试态特权 Helper 拒绝携带 get-task-allow 权限的调用方，防止调试器注入提权")
        }

        // Mode A: Apple Development / Developer ID signed Helper (has 10-char Apple TeamIdentifier)
        if let helperTeam = helperSelf.teamIdentifier, !helperTeam.isEmpty {
            guard caller.teamIdentifier == helperTeam else {
                return .rejected(
                    reason: "调用方 Team ID (\(caller.teamIdentifier ?? "nil")) 与 Helper Team ID (\(helperTeam)) 不一致"
                )
            }
            guard caller.passesAppleAnchorRequirement else {
                return .rejected(reason: "调用方未通过 Apple Generic CA 锚点签名要求校验")
            }
            return .authorized
        }

        // Mode B: Local fixed certificate signed Helper (e.g. "FORMA Dev" without Apple Team ID)
        // Enforce kSecCSStrictValidate + exact SHA-256 fingerprint match on the signing leaf certificate!
        guard let helperLeafHash = helperSelf.leafCertificateSHA256Hex, !helperLeafHash.isEmpty else {
            return .rejected(reason: "Helper 缺少可比对的签名证书锚点")
        }
        guard caller.leafCertificateSHA256Hex == helperLeafHash else {
            return .rejected(reason: "调用方签名证书指纹与 Helper 同源证书不一致")
        }

        return .authorized
    }

    // MARK: - Kernel audit_token_t & Security.framework Inspection

    public static func extractAuditToken(from connection: NSXPCConnection) -> audit_token_t? {
        let selector = Selector(("auditToken"))
        guard connection.responds(to: selector),
              let methodIMP = class_getMethodImplementation(object_getClass(connection), selector)
        else {
            return nil
        }

        typealias AuditTokenGetter = @convention(c) (AnyObject, Selector) -> audit_token_t
        let getter = unsafeBitCast(methodIMP, to: AuditTokenGetter.self)
        return getter(connection, selector)
    }

    public static func inspectGuestCodeSignature(
        auditToken: audit_token_t,
        expectedBundleID: String,
        expectedTeamID: String?
    ) -> CodeSignatureIdentitySnapshot? {
        var tokenCopy = auditToken
        let tokenData = withUnsafeBytes(of: &tokenCopy) { Data($0) }
        let attributes: [CFString: Any] = [
            kSecGuestAttributeAudit: tokenData
        ]

        var guestCode: SecCode?
        let copyStatus = SecCodeCopyGuestWithAttributes(
            nil,
            attributes as CFDictionary,
            SecCSFlags(),
            &guestCode
        )
        guard copyStatus == errSecSuccess, let guestCode else {
            return nil
        }

        return extractSnapshot(
            from: guestCode,
            expectedBundleID: expectedBundleID,
            expectedTeamID: expectedTeamID
        )
    }

    public static func inspectSelfCodeSignature() -> CodeSignatureIdentitySnapshot? {
        var selfCode: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let selfCode else {
            return nil
        }
        return extractSnapshot(from: selfCode, expectedBundleID: nil, expectedTeamID: nil)
    }

    public static func inspectDiskExecutableCodeSignature(
        path: String? = Bundle.main.executablePath ?? CommandLine.arguments.first
    ) -> CodeSignatureIdentitySnapshot? {
        guard let path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path) as CFURL
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode
        else {
            return nil
        }

        let strictFlags = SecCSFlags(rawValue: strictValidationFlag)
        let isValid = (SecStaticCodeCheckValidity(staticCode, strictFlags, nil) == errSecSuccess)

        var rawInfo: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any]
        else {
            return nil
        }

        let bundleID = info[kSecCodeInfoIdentifier as String] as? String
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        let signatureFlags = (info[kSecCodeInfoFlags as String] as? UInt32)
            ?? (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
            ?? 0
        let isAdHoc = (signatureFlags & adhocSignatureFlag) != 0
        let isHardened = (signatureFlags & hardenedRuntimeFlag) != 0

        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        let hasGetTaskAllow = Self.boolEntitlement(entitlements, key: entitlementGetTaskAllow)
        let hasDisableLibVal = Self.boolEntitlement(entitlements, key: entitlementDisableLibraryValidation)
        let hasAllowDyldEnv = Self.boolEntitlement(entitlements, key: entitlementAllowDyldEnvVars)

        var leafHashHex: String?
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leafCert = certs.first {
            let derData = SecCertificateCopyData(leafCert) as Data
            let digest = SHA256.hash(data: derData)
            leafHashHex = digest.map { String(format: "%02x", $0) }.joined()
        }

        var passesAppleAnchor = false
        if isValid, let bundleID, let teamID, !teamID.isEmpty {
            let reqText = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
            var requirement: SecRequirement?
            if SecRequirementCreateWithString(reqText as CFString, SecCSFlags(), &requirement) == errSecSuccess,
               let requirement {
                passesAppleAnchor = (SecStaticCodeCheckValidity(staticCode, strictFlags, requirement) == errSecSuccess)
            }
        }

        return CodeSignatureIdentitySnapshot(
            bundleIdentifier: bundleID,
            teamIdentifier: teamID,
            isAdHocSigned: isAdHoc,
            isHardenedRuntime: isHardened,
            isSignatureValid: isValid,
            passesAppleAnchorRequirement: passesAppleAnchor,
            leafCertificateSHA256Hex: leafHashHex,
            hasGetTaskAllow: hasGetTaskAllow,
            hasDisableLibraryValidation: hasDisableLibVal,
            hasAllowDyldEnvironmentVariables: hasAllowDyldEnv
        )
    }

    private static func extractSnapshot(
        from dynamicCode: SecCode,
        expectedBundleID: String?,
        expectedTeamID: String?
    ) -> CodeSignatureIdentitySnapshot? {
        let strictFlags = SecCSFlags(rawValue: strictValidationFlag)
        let dynamicValid = (SecCodeCheckValidity(dynamicCode, strictFlags, nil) == errSecSuccess)

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(dynamicCode, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode
        else {
            return nil
        }

        let staticStrictValid = (SecStaticCodeCheckValidity(staticCode, strictFlags, nil) == errSecSuccess)
        let isValid = dynamicValid && staticStrictValid

        var rawInfo: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any]
        else {
            return nil
        }

        let bundleID = info[kSecCodeInfoIdentifier as String] as? String
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        let signatureFlags = (info[kSecCodeInfoFlags as String] as? UInt32)
            ?? (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value
            ?? 0
        let isAdHoc = (signatureFlags & adhocSignatureFlag) != 0
        let isHardened = (signatureFlags & hardenedRuntimeFlag) != 0

        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        let hasGetTaskAllow = Self.boolEntitlement(entitlements, key: entitlementGetTaskAllow)
        let hasDisableLibVal = Self.boolEntitlement(entitlements, key: entitlementDisableLibraryValidation)
        let hasAllowDyldEnv = Self.boolEntitlement(entitlements, key: entitlementAllowDyldEnvVars)

        var leafHashHex: String?
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leafCert = certs.first {
            let derData = SecCertificateCopyData(leafCert) as Data
            let digest = SHA256.hash(data: derData)
            leafHashHex = digest.map { String(format: "%02x", $0) }.joined()
        }

        var passesAppleAnchor = false
        if isValid, let expectedBundleID, let expectedTeamID, !expectedTeamID.isEmpty {
            let reqText = "anchor apple generic and identifier \"\(expectedBundleID)\" and certificate leaf[subject.OU] = \"\(expectedTeamID)\""
            var requirement: SecRequirement?
            if SecRequirementCreateWithString(reqText as CFString, SecCSFlags(), &requirement) == errSecSuccess,
               let requirement {
                passesAppleAnchor = (SecCodeCheckValidity(dynamicCode, strictFlags, requirement) == errSecSuccess)
            }
        }

        return CodeSignatureIdentitySnapshot(
            bundleIdentifier: bundleID,
            teamIdentifier: teamID,
            isAdHocSigned: isAdHoc,
            isHardenedRuntime: isHardened,
            isSignatureValid: isValid,
            passesAppleAnchorRequirement: passesAppleAnchor,
            leafCertificateSHA256Hex: leafHashHex,
            hasGetTaskAllow: hasGetTaskAllow,
            hasDisableLibraryValidation: hasDisableLibVal,
            hasAllowDyldEnvironmentVariables: hasAllowDyldEnv
        )
    }

    private static func boolEntitlement(_ dict: [String: Any], key: String) -> Bool {
        if let boolVal = dict[key] as? Bool {
            return boolVal
        }
        if let numVal = dict[key] as? NSNumber {
            return numVal.boolValue
        }
        return false
    }
}
