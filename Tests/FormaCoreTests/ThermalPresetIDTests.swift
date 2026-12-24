import FormaCore
import Foundation
import Testing

@Suite("ThermalPresetID")
struct ThermalPresetIDTests {
    @Test("Canonical English IDs remain stable")
    func canonicalEnglishIDs() {
        #expect(ThermalPresetID.activeCooling == "preset.active_cooling")
        #expect(ThermalPresetID.maxPerformance == "preset.max_performance")
        #expect(ThermalPresetID.legacySilentBalanced == "preset.silent_balanced")

        #expect(ThermalPresetID.canonicalID(for: "preset.active_cooling") == "preset.active_cooling")
        #expect(ThermalPresetID.canonicalID(for: "preset.max_performance") == "preset.max_performance")
        #expect(ThermalPresetID.canonicalID(for: "preset.silent_balanced") == "preset.silent_balanced")
    }

    @Test("Legacy Chinese names and padded inputs normalize to canonical IDs")
    func legacyChineseNormalization() {
        #expect(ThermalPresetID.canonicalID(for: "积极散热") == ThermalPresetID.activeCooling)
        #expect(ThermalPresetID.canonicalID(for: "  积极散热\n") == ThermalPresetID.activeCooling)
        #expect(ThermalPresetID.canonicalID(for: "高负载开发") == ThermalPresetID.maxPerformance)
        #expect(ThermalPresetID.canonicalID(for: "\t 高负载开发  ") == ThermalPresetID.maxPerformance)
        #expect(ThermalPresetID.canonicalID(for: "静音均衡") == ThermalPresetID.legacySilentBalanced)
        #expect(ThermalPresetID.canonicalID(for: "  静音均衡\t\n") == ThermalPresetID.legacySilentBalanced)
        #expect(ThermalPresetID.canonicalID(for: "  preset.active_cooling  ") == ThermalPresetID.activeCooling)
    }

    @Test("Display names resolve English IDs, legacy Chinese names, and padded inputs")
    func displayNameResolution() {
        #expect(ThermalPresetID.displayName(for: "preset.active_cooling") == "积极散热")
        #expect(ThermalPresetID.displayName(for: "preset.max_performance") == "高负载开发")
        #expect(ThermalPresetID.displayName(for: "preset.silent_balanced") == "静音均衡")

        #expect(ThermalPresetID.displayName(for: "积极散热") == "积极散热")
        #expect(ThermalPresetID.displayName(for: "  积极散热  ") == "积极散热")
        #expect(ThermalPresetID.displayName(for: "高负载开发") == "高负载开发")
        #expect(ThermalPresetID.displayName(for: "\n高负载开发\t") == "高负载开发")
        #expect(ThermalPresetID.displayName(for: "静音均衡") == "静音均衡")
        #expect(ThermalPresetID.displayName(for: "  静音均衡  ") == "静音均衡")
    }

    @Test("Legacy silent preset predicate matches both English ID and legacy Chinese name")
    func legacySilentPresetDetection() {
        #expect(ThermalPresetID.isLegacySilentPreset("preset.silent_balanced") == true)
        #expect(ThermalPresetID.isLegacySilentPreset("  preset.silent_balanced\n") == true)
        #expect(ThermalPresetID.isLegacySilentPreset("静音均衡") == true)
        #expect(ThermalPresetID.isLegacySilentPreset("\t静音均衡  ") == true)

        #expect(ThermalPresetID.isLegacySilentPreset("preset.active_cooling") == false)
        #expect(ThermalPresetID.isLegacySilentPreset("积极散热") == false)
        #expect(ThermalPresetID.isLegacySilentPreset("preset.max_performance") == false)
        #expect(ThermalPresetID.isLegacySilentPreset("高负载开发") == false)
        #expect(ThermalPresetID.isLegacySilentPreset("custom.quiet") == false)
        #expect(ThermalPresetID.isLegacySilentPreset("") == false)
    }

    @Test("Unknown custom keys return trimmed raw value without remapping")
    func unknownCustomKeys() {
        #expect(ThermalPresetID.canonicalID(for: "  custom.night_mode \n") == "custom.night_mode")
        #expect(ThermalPresetID.displayName(for: "  custom.night_mode \n") == "custom.night_mode")
        #expect(ThermalPresetID.canonicalID(for: "  强效降温  ") == "强效降温")
        #expect(ThermalPresetID.displayName(for: "  强效降温  ") == "强效降温")
        #expect(ThermalPresetID.canonicalID(for: "   ") == "")
        #expect(ThermalPresetID.displayName(for: "   ") == "")
    }

    @Test("ThermalControlMode formats preset displayName without leaking raw IDs and keeps Codable shape")
    func thermalControlModeDisplayNameAndCodable() throws {
        #expect(ThermalControlMode.preset("preset.active_cooling").displayName == "预设：积极散热")
        #expect(ThermalControlMode.preset("preset.max_performance").displayName == "预设：高负载开发")
        #expect(ThermalControlMode.preset("preset.silent_balanced").displayName == "预设：静音均衡")
        #expect(ThermalControlMode.preset("  积极散热  ").displayName == "预设：积极散热")
        #expect(ThermalControlMode.preset("  custom.studio  ").displayName == "预设：custom.studio")

        let mode = ThermalControlMode.preset(ThermalPresetID.activeCooling)
        let data = try JSONEncoder().encode(mode)
        let jsonObject = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let presetPayload = jsonObject?["preset"] as? [String: Any]
        #expect(presetPayload?["_0"] as? String == "preset.active_cooling")
        #expect(try JSONDecoder().decode(ThermalControlMode.self, from: data) == mode)
    }
}
