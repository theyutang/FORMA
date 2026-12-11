import Foundation
import os
import Security

public final class PerDeviceVolumeStore: Sendable {
    public static let memoryMapDefaultsKey = "forma.audio.deviceVolumeMemory"
    public static let memoryEnabledDefaultsKey = "forma.audio.volumeMemoryEnabled"
    public static let confirmedCaptureSignatureKey = "forma.audio.confirmedCaptureCodeSignature"

    private struct State: Sendable {
        var isEnabled: Bool
        var volumesByUID: [String: Double]
        var confirmedSignatureID: String?
    }

    private nonisolated(unsafe) let userDefaults: UserDefaults
    private let lock: OSAllocatedUnfairLock<State>

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        let initialEnabled: Bool
        if userDefaults.object(forKey: Self.memoryEnabledDefaultsKey) != nil {
            initialEnabled = userDefaults.bool(forKey: Self.memoryEnabledDefaultsKey)
        } else {
            initialEnabled = true
        }

        var sanitized: [String: Double] = [:]
        if let rawDict = userDefaults.dictionary(forKey: Self.memoryMapDefaultsKey) {
            for (uid, rawVal) in rawDict {
                if let number = rawVal as? NSNumber {
                    sanitized[uid] = Self.clamp(number.doubleValue)
                } else if let dbl = rawVal as? Double {
                    sanitized[uid] = Self.clamp(dbl)
                }
            }
        }

        let savedSig = userDefaults.string(forKey: Self.confirmedCaptureSignatureKey)

        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                isEnabled: initialEnabled,
                volumesByUID: sanitized,
                confirmedSignatureID: savedSig
            )
        )
    }

    public var isEnabled: Bool {
        lock.withLock { $0.isEnabled }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.withLock { state in
            state.isEnabled = enabled
        }
        userDefaults.set(enabled, forKey: Self.memoryEnabledDefaultsKey)
    }

    public func rememberedVolume(for deviceUID: String) -> Double? {
        guard !deviceUID.isEmpty else { return nil }
        return lock.withLock { $0.volumesByUID[deviceUID] }
    }

    public func allRememberedVolumes() -> [String: Double] {
        lock.withLock { $0.volumesByUID }
    }

    public func saveVolume(_ volume: Double, for deviceUID: String) {
        guard !deviceUID.isEmpty else { return }
        let clamped = Self.clamp(volume)
        let snapshot = lock.withLock { state -> [String: Double] in
            state.volumesByUID[deviceUID] = clamped
            return state.volumesByUID
        }
        userDefaults.set(snapshot, forKey: Self.memoryMapDefaultsKey)
    }

    public func removeVolume(for deviceUID: String) {
        let snapshot = lock.withLock { state -> [String: Double] in
            state.volumesByUID.removeValue(forKey: deviceUID)
            return state.volumesByUID
        }
        userDefaults.set(snapshot, forKey: Self.memoryMapDefaultsKey)
    }

    public func clearAll() {
        lock.withLock { state in
            state.volumesByUID.removeAll()
        }
        userDefaults.removeObject(forKey: Self.memoryMapDefaultsKey)
    }

    // MARK: - Code-Signature-Scoped AudioCapture Confirmation Persistence

    public func isCaptureConfirmed(forSignature signatureID: String) -> Bool {
        guard !signatureID.isEmpty else { return false }
        return lock.withLock { $0.confirmedSignatureID == signatureID }
    }

    public func markCaptureConfirmed(forSignature signatureID: String) {
        guard !signatureID.isEmpty else { return }
        lock.withLock { state in
            state.confirmedSignatureID = signatureID
        }
        userDefaults.set(signatureID, forKey: Self.confirmedCaptureSignatureKey)
    }

    public func clearCaptureConfirmation() {
        lock.withLock { state in
            state.confirmedSignatureID = nil
        }
        userDefaults.removeObject(forKey: Self.confirmedCaptureSignatureKey)
    }

    public static func readCurrentProcessCodeSignatureID() -> String {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess,
              let selfCode
        else {
            return Bundle.main.executablePath ?? "forma-unsigned"
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess,
              let staticCode
        else {
            return Bundle.main.executablePath ?? "forma-unsigned"
        }

        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any]
        else {
            return Bundle.main.executablePath ?? "forma-unsigned"
        }

        // Only persist across launches for non-adhoc (fixed certificate, e.g. FORMA Dev) signatures,
        // or keyed by exact unique cdhash so ad-hoc rebuilds automatically re-verify!
        if let uniqueData = info[kSecCodeInfoUnique as String] as? Data, !uniqueData.isEmpty {
            let flags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
            let isAdHoc = (flags & 0x0002) != 0
            if !isAdHoc, let identifier = info[kSecCodeInfoIdentifier as String] as? String {
                let teamOrCert = (info[kSecCodeInfoTeamIdentifier as String] as? String) ?? "local-cert"
                return "designated:\(identifier):\(teamOrCert)"
            }
            let hex = uniqueData.map { String(format: "%02x", $0) }.joined()
            return "cdhash:\(hex)"
        }

        return Bundle.main.executablePath ?? "forma-unsigned"
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }
}
