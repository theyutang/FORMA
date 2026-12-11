import FormaCore
import Foundation
import Testing

@Suite("FormaCore Models & Errors")
struct FormaCoreModelsTests {
    @Test("FormaError produces clear localized descriptions")
    func errorDescriptions() {
        let errors: [FormaError] = [
            .moduleUnavailable(.display, reason: "待接入"),
            .capabilityUnsupported("无电池"),
            .permissionDenied(.accessibility),
            .hardwareProbeFailed(component: "SMC", code: -1, message: "not found"),
            .hardwareIOFailed(component: "DDC", code: -536870212, message: "timeout"),
            .helperConnectionFailed(reason: "not registered"),
            .safetyClampViolation(requestedRPM: 0, minimumSafeRPM: 1200, maximumSafeRPM: 4900),
            .invalidParameter("brightness out of range")
        ]

        for error in errors {
            #expect((error.errorDescription ?? "").isEmpty == false)
        }
    }

    @Test("FormaModuleID and SamplingMode support Codable round-trip")
    func codableRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for moduleID in FormaModuleID.allCases {
            let data = try encoder.encode(moduleID)
            let decoded = try decoder.decode(FormaModuleID.self, from: data)
            #expect(decoded == moduleID)
        }

        for mode in SamplingMode.allCases {
            let data = try encoder.encode(mode)
            let decoded = try decoder.decode(SamplingMode.self, from: data)
            #expect(decoded == mode)
        }
    }

    @Test("DisplayCapability formats resolution, HiDPI, and refresh rate")
    func displayFormatting() {
        let hiDPI = DisplayCapability(
            id: 10,
            name: "External 4K Display",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 119.98,
            controlMode: .unprobed
        )

        #expect(hiDPI.pixelResolutionText == "3840×2160")
        #expect(hiDPI.logicalResolutionText == "1920×1080")
        #expect(hiDPI.isHiDPI == true)
        #expect(hiDPI.refreshRateText == "120 Hz")

        let unknownHz = DisplayCapability(
            id: 11,
            name: "Generic",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 1920,
            pixelHeight: 1080,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 0,
            controlMode: .softwareGammaOverlay
        )

        #expect(unknownHz.isHiDPI == false)
        #expect(unknownHz.refreshRateText == nil)
    }
}
