import FormaCore
import Foundation
import os

public final class AppSleepRuleStore: Sendable {
    public static let defaultStorageKey = "forma.system.appSleepRules.v1"

    private nonisolated(unsafe) let defaults: UserDefaults
    private let storageKey: String
    private let lock = OSAllocatedUnfairLock(initialState: [AppSleepRule]())

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = AppSleepRuleStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        let loaded = Self.decodeRules(from: defaults, key: storageKey)
        lock.withLock { $0 = loaded }
    }

    public func allRules() -> [AppSleepRule] {
        lock.withLock { $0 }
    }

    @discardableResult
    public func upsert(_ rule: AppSleepRule) -> [AppSleepRule] {
        let trimmedBundleID = rule.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundleID.isEmpty else {
            return allRules()
        }
        let cleanName = rule.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = AppSleepRule(
            bundleID: trimmedBundleID,
            appName: cleanName.isEmpty ? trimmedBundleID : cleanName,
            assertionMode: rule.assertionMode == .inactive ? .preventIdleSleep : rule.assertionMode,
            isEnabled: rule.isEnabled
        )

        let updated = lock.withLock { rules -> [AppSleepRule] in
            if let existingIndex = rules.firstIndex(where: { $0.bundleID == trimmedBundleID }) {
                rules[existingIndex] = normalized
            } else {
                rules.append(normalized)
            }
            rules.sort {
                $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
            }
            return rules
        }
        persist(updated)
        return updated
    }

    @discardableResult
    public func remove(bundleID: String) -> [AppSleepRule] {
        let updated = lock.withLock { rules -> [AppSleepRule] in
            rules.removeAll { $0.bundleID == bundleID }
            return rules
        }
        persist(updated)
        return updated
    }

    @discardableResult
    public func setEnabled(_ isEnabled: Bool, bundleID: String) -> [AppSleepRule] {
        let updated = lock.withLock { rules -> [AppSleepRule] in
            if let index = rules.firstIndex(where: { $0.bundleID == bundleID }) {
                rules[index].isEnabled = isEnabled
            }
            return rules
        }
        persist(updated)
        return updated
    }

    private func persist(_ rules: [AppSleepRule]) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func decodeRules(from defaults: UserDefaults, key: String) -> [AppSleepRule] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([AppSleepRule].self, from: data)
        else {
            return []
        }
        return decoded
            .filter { !$0.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map {
                AppSleepRule(
                    bundleID: $0.bundleID,
                    appName: $0.appName,
                    assertionMode: $0.assertionMode == .inactive ? .preventIdleSleep : $0.assertionMode,
                    isEnabled: $0.isEnabled
                )
            }
    }
}
