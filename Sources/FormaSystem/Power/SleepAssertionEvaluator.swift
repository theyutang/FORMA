import FormaCore
import Foundation

public struct SleepAssertionEvaluationResult: Sendable, Equatable {
    public let effectiveMode: SleepAssertionMode
    public let manualMode: SleepAssertionMode
    public let durationPreset: SleepAssertionDurationPreset
    public let expiresAt: Date?
    public let activeRuleMatchedApps: [String]
    public let activeRuleMatchedBundleIDs: Set<String>
    public let reasonText: String

    public init(
        effectiveMode: SleepAssertionMode,
        manualMode: SleepAssertionMode,
        durationPreset: SleepAssertionDurationPreset,
        expiresAt: Date?,
        activeRuleMatchedApps: [String],
        activeRuleMatchedBundleIDs: Set<String> = [],
        reasonText: String
    ) {
        self.effectiveMode = effectiveMode
        self.manualMode = manualMode
        self.durationPreset = durationPreset
        self.expiresAt = expiresAt
        self.activeRuleMatchedApps = activeRuleMatchedApps
        self.activeRuleMatchedBundleIDs = activeRuleMatchedBundleIDs
        self.reasonText = reasonText
    }
}

public enum SleepAssertionEvaluator {
    public static func evaluate(
        manualMode: SleepAssertionMode,
        durationPreset: SleepAssertionDurationPreset,
        expiresAt: Date?,
        rules: [AppSleepRule],
        runningApps: [RunningApplicationSnapshot],
        now: Date
    ) -> SleepAssertionEvaluationResult {
        var resolvedManualMode = manualMode
        var resolvedDuration = durationPreset
        var resolvedExpiresAt = expiresAt

        if resolvedManualMode.isPreventingSleep,
           let exp = resolvedExpiresAt,
           now >= exp {
            resolvedManualMode = .inactive
            resolvedDuration = .indefinite
            resolvedExpiresAt = nil
        }

        if !resolvedManualMode.isPreventingSleep {
            resolvedExpiresAt = nil
        }

        let runningByBundleID = Dictionary(
            runningApps.map { ($0.bundleID, $0.localizedName) },
            uniquingKeysWith: { first, _ in first }
        )

        var matchedAppNames: [String] = []
        var matchedBundleIDs = Set<String>()
        var strongestRuleMode: SleepAssertionMode = .inactive

        for rule in rules where rule.isEnabled {
            if let liveName = runningByBundleID[rule.bundleID] {
                let display = rule.appName.isEmpty ? liveName : rule.appName
                matchedAppNames.append(display)
                matchedBundleIDs.insert(rule.bundleID)
                strongestRuleMode = strongestRuleMode.stronger(with: rule.assertionMode)
            }
        }

        let effectiveMode = resolvedManualMode.stronger(with: strongestRuleMode)
        let reasonText: String
        if !effectiveMode.isPreventingSleep {
            reasonText = "FORMA Sleep Assertion Inactive"
        } else if resolvedManualMode.priorityRank >= strongestRuleMode.priorityRank && resolvedManualMode.isPreventingSleep {
            reasonText = "FORMA Manual \(effectiveMode.rawValue) (\(resolvedDuration.shortLabel))"
        } else {
            let joinedApps = matchedAppNames.joined(separator: ", ")
            reasonText = "FORMA Auto Rule (\(joinedApps))"
        }

        return SleepAssertionEvaluationResult(
            effectiveMode: effectiveMode,
            manualMode: resolvedManualMode,
            durationPreset: resolvedDuration,
            expiresAt: resolvedExpiresAt,
            activeRuleMatchedApps: matchedAppNames,
            activeRuleMatchedBundleIDs: matchedBundleIDs,
            reasonText: reasonText
        )
    }
}
