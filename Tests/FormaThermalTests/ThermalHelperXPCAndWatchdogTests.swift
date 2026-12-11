import AppKit
import FormaCore
import FormaThermal
import FormaThermalHelperCore
import Foundation
import IOKit
import os
import Testing

// MARK: - Simulated M4 AppleSMC Read/Write Hardware Harness

private final class SimulatedM4SMCWriteHarness: Sendable {
    struct State: Sendable {
        var nextConnID: io_connect_t = 500
        var activeConnID: io_connect_t = 0
        var openCount = 0
        var closeCount = 0
        var fNum: UInt8 = 1
        var f0Md: UInt8 = 0
        var f0Tg: Float = 1000.0
        var f0Ac: Float = 1001.0
        var f0Mn: Float = 1000.0
        var f0Mx: Float = 4900.0
        var tcmz: Float = 52.0
        var tp01: Float = 54.0
        var failTargetWrite = false
        var failAllTemperatureReads = false
        var injectNextCallStaleConn = false
        var asyncSettleReadDelayPerWrite = 0
        var pendingF0MdValue: UInt8?
        var pendingF0MdRemainingReads = 0
        var pendingF0TgValue: Float?
        var pendingF0TgRemainingReads = 0
        var keyInfoQueryCountByName: [String: Int] = [:]
        var writeLog: [(key: String, decodedValue: Double)] = []
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    var driver: SMCWriteDriver {
        SMCWriteDriver(
            openConnection: { [lock] in
                lock.withLock { state in
                    state.nextConnID += 1
                    state.activeConnID = state.nextConnID
                    state.openCount += 1
                    return (KERN_SUCCESS, state.activeConnID)
                }
            },
            closeConnection: { [lock] conn in
                lock.withLock { state in
                    if state.activeConnID == conn {
                        state.activeConnID = 0
                    }
                    state.closeCount += 1
                    return KERN_SUCCESS
                }
            },
            callStruct: { [lock] conn, req in
                guard SMCWriteSelector.isAllowedSubcommand(req.data8, keyCode: req.key) else {
                    return (kIOReturnNotPermitted, SMCParamStruct())
                }

                return lock.withLock { state in
                    if state.injectNextCallStaleConn {
                        state.injectNextCallStaleConn = false
                        return (kIOReturnNotOpen, SMCParamStruct())
                    }
                    guard conn != 0, conn == state.activeConnID else {
                        return (kIOReturnNotOpen, SMCParamStruct())
                    }

                    let keyName = SMCDataDecoder.fourCCString(req.key)
                    var out = SMCParamStruct()
                    out.result = 0

                    switch req.data8 {
                    case SMCWriteSelector.getKeyInfo:
                        state.keyInfoQueryCountByName[keyName, default: 0] += 1
                        switch keyName {
                        case "FNum":
                            out.keyInfo = SMCKeyInfoData(
                                dataSize: 1,
                                dataType: SMCDataDecoder.fourCC("ui8 "),
                                dataAttributes: 0x80
                            )
                        case "F0Md":
                            out.keyInfo = SMCKeyInfoData(
                                dataSize: 1,
                                dataType: SMCDataDecoder.fourCC("ui8 "),
                                dataAttributes: 0xD0
                            )
                        case "F0Tg":
                            out.keyInfo = SMCKeyInfoData(
                                dataSize: 4,
                                dataType: SMCDataDecoder.fourCC("flt "),
                                dataAttributes: 0xD4
                            )
                        case "F0Ac", "F0Mn", "F0Mx":
                            out.keyInfo = SMCKeyInfoData(
                                dataSize: 4,
                                dataType: SMCDataDecoder.fourCC("flt "),
                                dataAttributes: 0x84
                            )
                        case "TCMz", "Tp01":
                            out.keyInfo = SMCKeyInfoData(
                                dataSize: 4,
                                dataType: SMCDataDecoder.fourCC("flt "),
                                dataAttributes: 0x85
                            )
                        default:
                            out.result = 132 // Key not found (e.g. 'Ftst', 'FS! ' absent on M4)
                        }

                    case SMCWriteSelector.readKey:
                        switch keyName {
                        case "FNum":
                            out.setBytes([state.fNum])
                        case "F0Md":
                            if let pending = state.pendingF0MdValue {
                                if state.pendingF0MdRemainingReads > 0 {
                                    state.pendingF0MdRemainingReads -= 1
                                } else {
                                    state.f0Md = pending
                                    if pending == 0 {
                                        state.f0Tg = 1000.0
                                        state.pendingF0TgValue = nil
                                        state.pendingF0TgRemainingReads = 0
                                    }
                                    state.pendingF0MdValue = nil
                                }
                            }
                            out.setBytes([state.f0Md])
                        case "F0Tg":
                            if let pending = state.pendingF0TgValue {
                                if state.pendingF0TgRemainingReads > 0 {
                                    state.pendingF0TgRemainingReads -= 1
                                } else {
                                    state.f0Tg = pending
                                    state.pendingF0TgValue = nil
                                }
                            }
                            if let bytes = SMCDataDecoder.encodeWriteBytes(
                                value: Double(state.f0Tg),
                                dataType: "flt ",
                                dataSize: 4
                            ) {
                                out.setBytes(bytes)
                            }
                        case "F0Ac":
                            if let bytes = SMCDataDecoder.encodeWriteBytes(
                                value: Double(state.f0Ac),
                                dataType: "flt ",
                                dataSize: 4
                            ) {
                                out.setBytes(bytes)
                            }
                        case "F0Mn":
                            if let bytes = SMCDataDecoder.encodeWriteBytes(
                                value: Double(state.f0Mn),
                                dataType: "flt ",
                                dataSize: 4
                            ) {
                                out.setBytes(bytes)
                            }
                        case "F0Mx":
                            if let bytes = SMCDataDecoder.encodeWriteBytes(
                                value: Double(state.f0Mx),
                                dataType: "flt ",
                                dataSize: 4
                            ) {
                                out.setBytes(bytes)
                            }
                        case "TCMz":
                            if state.failAllTemperatureReads {
                                out.result = 132
                            } else if let bytes = SMCDataDecoder.encodeWriteBytes(
                                value: Double(state.tcmz),
                                dataType: "flt ",
                                dataSize: 4
                            ) {
                                out.setBytes(bytes)
                            }
                        case "Tp01":
                            if state.failAllTemperatureReads {
                                out.result = 132
                            } else if let bytes = SMCDataDecoder.encodeWriteBytes(
                                value: Double(state.tp01),
                                dataType: "flt ",
                                dataSize: 4
                            ) {
                                out.setBytes(bytes)
                            }
                        default:
                            out.result = 132
                        }

                    case SMCWriteSelector.writeKey:
                        let rawSlice = req.prefixBytes(Int(req.keyInfo.dataSize))
                        switch keyName {
                        case "F0Md":
                            guard let byte = rawSlice.first else {
                                out.result = 1
                                break
                            }
                            if state.asyncSettleReadDelayPerWrite > 0 {
                                state.pendingF0MdValue = byte
                                state.pendingF0MdRemainingReads = state.asyncSettleReadDelayPerWrite
                            } else {
                                state.f0Md = byte
                                if byte == 0 {
                                    state.f0Tg = 1000.0 // Firmware fc0T resumes control on M4
                                }
                            }
                            state.writeLog.append((key: "F0Md", decodedValue: Double(byte)))

                        case "F0Tg":
                            if state.failTargetWrite {
                                out.result = 134 // Simulate SMC write error on F0Tg
                                break
                            }
                            guard let decoded = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: rawSlice) else {
                                out.result = 1
                                break
                            }
                            if state.asyncSettleReadDelayPerWrite > 0 {
                                state.pendingF0TgValue = Float(decoded)
                                state.pendingF0TgRemainingReads = state.asyncSettleReadDelayPerWrite
                            } else {
                                state.f0Tg = Float(decoded)
                            }
                            state.writeLog.append((key: "F0Tg", decodedValue: decoded))

                        default:
                            out.result = 132
                        }

                    default:
                        return (kIOReturnBadArgument, SMCParamStruct())
                    }

                    return (KERN_SUCCESS, out)
                }
            }
        )
    }
}

private struct AllowAllTestAuthorizer: XPCConnectionAuthorizing {
    func authorize(connection: NSXPCConnection) -> CallerAuthorizationDecision {
        .authorized
    }
}

private final class ToggleableTestAuthorizer: XPCConnectionAuthorizing, Sendable {
    let allowNextLock = OSAllocatedUnfairLock<Bool>(initialState: true)

    func authorize(connection: NSXPCConnection) -> CallerAuthorizationDecision {
        allowNextLock.withLock { allowed in
            allowed ? .authorized : .rejected(reason: "Simulated unauthorized intruder")
        }
    }
}

private struct SendableXPCEndpoint: @unchecked Sendable {
    let endpoint: NSXPCListenerEndpoint
}

private final class DynamicThermalBackend: ThermalHardwareBackend, Sendable {
    struct State: Sendable {
        var cpuCelsius: Double = 55.0
        var currentRPM: Int = 1200
        var smcConnected = true
        var sampleCount = 0
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    func readFanCount() -> Int? { 1 }

    func sampleRawState() -> RawThermalHardwareSample {
        lock.withLock { state in
            state.sampleCount += 1
            let fans = state.smcConnected
                ? [FanReading(index: 0, currentRPM: state.currentRPM, minimumSafeRPM: 1000, maximumSafeRPM: 4900)]
                : []
            let sensors = state.smcConnected
                ? [
                    ThermalSensorReading(
                        id: "smc:TCMz",
                        label: "CPU 峰值核心簇 (TCMz)",
                        celsius: state.cpuCelsius,
                        category: .cpu,
                        source: .smc,
                        rawKey: "TCMz",
                        isPrimaryRepresentative: true
                    )
                ]
                : []
            return RawThermalHardwareSample(
                smcConnected: state.smcConnected,
                fanCount: 1,
                fans: fans,
                sensors: sensors,
                iohidSensorCount: 0,
                thermalPressure: .nominal
            )
        }
    }

    func close() {}
}

private actor ThrowingRestoreMockHelperClient: ThermalHelperControlling {
    var setTargetCalls = 0
    var restoreCalls = 0

    func currentHelperStatus() async -> HelperStatus { .connected }
    func registerDaemon() async throws -> HelperStatus { .connected }

    func connectAndPing() async throws -> ThermalHelperPingReply {
        ThermalHelperPingReply(isReachable: true, isManualOverrideActive: false, fanCount: 1, helperVersion: "1.0.0")
    }

    func setFanTargetRPM(fanIndex: Int, targetRPM: Int) async throws -> Int {
        setTargetCalls += 1
        return targetRPM
    }

    func restoreSystemAutoControl() async throws {
        restoreCalls += 1
        throw FormaError.helperConnectionFailed(reason: "Simulated XPC transport failure during restore")
    }

    func sendHeartbeat() async throws -> ThermalHelperHeartbeatReply {
        ThermalHelperHeartbeatReply(accepted: true, isManualOverrideActive: true)
    }

    func disconnect() async {}
    func setDisconnectHandler(_ handler: (@Sendable () -> Void)?) async {}
}

// MARK: - Phase 2 Privileged Helper XPC, Hard Clamping, AuditToken & Multi-Source Watchdog Suite

@Suite("THRM-005B Privileged Helper XPC, Hard Clamping, AuditToken & Watchdog")
struct ThermalHelperXPCAndWatchdogTests {
    @Test("Helper AppleSMCWriteController enforces secondary [F0Mn, F0Mx] hard clamping, blocks non-whitelisted keys, and rolls back F0Md=0 on F0Tg failure")
    func helperSecondaryHardClampingAndWriteRollback() throws {
        for allowed in ["F0Md", "F0Tg", "F1Md", "F1Tg", "Ftst"] {
            #expect(SMCWriteSelector.isAllowedWriteKeyName(allowed) == true)
        }
        // Include multi-byte UTF-8 combining sequence ("F0M\u{0301}") that has .count == 3/4 edge cases -> strictly rejected by utf8.count == 4!
        for forbidden in ["#KEY", "FNum", "F0Ac", "F0Mn", "F0Mx", "FS! ", "Tp01", "TCMz", "F8Md", "F0St", "F0M\u{0301}"] {
            #expect(SMCWriteSelector.isAllowedWriteKeyName(forbidden) == false)
            #expect(
                SMCWriteSelector.isAllowedSubcommand(
                    SMCWriteSelector.writeKey,
                    keyCode: SMCDataDecoder.fourCC(forbidden)
                ) == false
            )
        }

        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)

        for unsafeLow in [-500, 0, 1, 600, 999] {
            let clamped = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: unsafeLow)
            #expect(clamped.effectiveRPM == 1000)
            #expect(clamped.wasClampedBelowMinimum == true)
            let state = harness.lock.withLock { $0 }
            #expect(state.f0Md == 1)
            #expect(state.f0Tg == 1000.0)
        }

        harness.lock.withLock { $0.writeLog.removeAll() }
        let clampedHigh = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: 8500)
        #expect(clampedHigh.effectiveRPM == 4900)
        #expect(clampedHigh.wasClampedAboveMaximum == true)
        let writeSequence = harness.lock.withLock { $0.writeLog }
        #expect(writeSequence.count == 2)
        #expect(writeSequence[0].key == "F0Md" && writeSequence[0].decodedValue == 1.0)
        #expect(writeSequence[1].key == "F0Tg" && writeSequence[1].decodedValue == 4900.0)

        // Inject F0Tg write failure + stale connection during rollback -> 3x retry rollback reconnects and restores F0Md == 0!
        harness.lock.withLock { state in
            state.f0Md = 0
            state.failTargetWrite = true
            state.writeLog.removeAll()
        }
        #expect(throws: FormaError.self) {
            _ = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: 2600)
        }
        let afterRollback = harness.lock.withLock { $0 }
        #expect(afterRollback.f0Md == 0)
        #expect(afterRollback.writeLog.last?.key == "F0Md" && afterRollback.writeLog.last?.decodedValue == 0.0)

        harness.lock.withLock { $0.failTargetWrite = false }
        _ = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: 3100)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        harness.lock.withLock { $0.injectNextCallStaleConn = true }
        try controller.restoreSystemAutoControl()
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        controller.close()
    }

    @Test("Watchdog 5.0s monotonic heartbeat timeout restores native AppleSMC auto control and ignores NTP wall-clock rollback (QA Regression #4)")
    func watchdogFiveSecondMonotonicTimeoutAndWallClockRollbackImmunity() async throws {
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)
        let virtualUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 10_000.0)
        let virtualWallClock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))

        let service = ThermalHelperService(
            hardware: controller,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 5.0,
            watchdogPollInterval: .milliseconds(35),
            monotonicSeconds: { virtualUptime.withLock { $0 } },
            wallClockNow: { virtualWallClock.withLock { $0 } }
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        let applied = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2800)
        #expect(applied == 2800)
        #expect(service.isManualOverrideActive == true)
        #expect(harness.lock.withLock { $0.f0Md } == 1)

        // Jump wall-clock BACKWARD by 1 hour (-3600s) while monotonic uptime advances +2.0s -> heartbeat MUST stay healthy
        virtualWallClock.withLock { $0 = $0.addingTimeInterval(-3600) }
        virtualUptime.withLock { $0 += 2.0 }
        let hb = try await client.sendHeartbeat()
        #expect(hb.accepted == true && hb.isManualOverrideActive == true)

        // Advance monotonic +4.5s (still < 5.0s) while wall-clock jumps FORWARD +86400s -> MUST NOT false-trigger!
        virtualWallClock.withLock { $0 = $0.addingTimeInterval(86_400) }
        virtualUptime.withLock { $0 += 4.5 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(service.isManualOverrideActive == true)
        #expect(harness.lock.withLock { $0.f0Md } == 1)

        // Advance monotonic +0.7s (total 5.2s >= 5.0s) while wall-clock jumps BACKWARD -172800s -> Watchdog MUST fire right on schedule!
        virtualWallClock.withLock { $0 = $0.addingTimeInterval(-172_800) }
        virtualUptime.withLock { $0 += 0.7 }
        try await Task.sleep(for: .milliseconds(90))
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .heartbeatTimeout)

        await client.disconnect()
        listener.invalidate()
        controller.close()
    }

    @Test("XPC client disconnection, sleep/wake gate, over-temperature (>=105°C), and sensor failures all immediately restore F0Md=0")
    func multiSourceWatchdogDisconnectSleepAndOvertempFallbacks() async throws {
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)
        let service = ThermalHelperService(
            hardware: controller,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 5.0,
            watchdogPollInterval: .milliseconds(35),
            emergencyAutoFallbackCelsius: 105.0,
            maxConsecutiveSensorFailures: 2
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let makeClient = {
            ThermalHelperXPCClient(
                daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
                makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
            )
        }

        // Source A: Abrupt XPC client disconnect / crash immediately restores F0Md = 0
        let client1 = makeClient()
        _ = try await client1.setFanTargetRPM(fanIndex: 0, targetRPM: 3200)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        await client1.disconnect()
        try await Task.sleep(for: .milliseconds(70))
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .xpcDisconnected)

        // Source B: System sleep synchronously restores F0Md = 0, locks sleep gate, rejects writes while asleep, and unlocks on wake
        let client2 = makeClient()
        _ = try await client2.setFanTargetRPM(fanIndex: 0, targetRPM: 3000)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        service.handleSystemWillSleep()
        #expect(service.isSleeping == true)
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(harness.lock.withLock { $0.activeConnID } == 0)
        #expect(service.restoreHistory.last?.reason == .systemWillSleep)

        // Attempting to write while sleeping MUST be rejected!
        await #expect(throws: FormaError.self) {
            _ = try await client2.setFanTargetRPM(fanIndex: 0, targetRPM: 2800)
        }
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        // System powers back on -> clears sleep gate
        service.handleSystemDidWake()
        #expect(service.isSleeping == false)

        // Source C: Emergency over-temperature (>= 105°C) immediately restores native AppleSMC auto protection
        _ = try await client2.setFanTargetRPM(fanIndex: 0, targetRPM: 2500)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        harness.lock.withLock { $0.tp01 = 106.5 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .emergencyOverTemperature)

        // Source D: Consecutive temperature sensor failures restore native AppleSMC auto control
        harness.lock.withLock { $0.tp01 = 58.0 }
        _ = try await client2.setFanTargetRPM(fanIndex: 0, targetRPM: 2400)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        harness.lock.withLock { $0.failAllTemperatureReads = true }
        try await Task.sleep(for: .milliseconds(110))
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .sensorAnomalyOrFailure)

        await client2.disconnect()
        listener.invalidate()
        controller.close()
    }

    @Test("QA Regression #1: Old XPC connection disconnect and rejected unauthorized intruder never kill newer active owner, and XPCClient deinit invalidates immediately")
    func multiConnectionOwnershipAndClientDeinitFallback() async throws {
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)
        let toggleAuthorizer = ToggleableTestAuthorizer()
        let service = ThermalHelperService(
            hardware: controller,
            authorizer: toggleAuthorizer,
            watchdogTimeoutSeconds: 5.0,
            watchdogPollInterval: .milliseconds(40)
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        // 1. Client A sets 2500 RPM
        let clientA = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )
        _ = try await clientA.setFanTargetRPM(fanIndex: 0, targetRPM: 2500)
        #expect(harness.lock.withLock { $0.f0Tg } == 2500.0)

        // 2. Client B connects and takes over ownership at 3600 RPM
        var clientB: ThermalHelperXPCClient? = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )
        _ = try await clientB?.setFanTargetRPM(fanIndex: 0, targetRPM: 3600)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        #expect(harness.lock.withLock { $0.f0Tg } == 3600.0)

        // 3. Old Client A disconnects -> MUST NOT kill Client B's active 3600 RPM override!
        await clientA.disconnect()
        try await Task.sleep(for: .milliseconds(70))
        #expect(service.isManualOverrideActive == true)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        #expect(harness.lock.withLock { $0.f0Tg } == 3600.0)

        // 4. Unauthorized intruder Client C is rejected by listener -> MUST NOT disturb Client B's active session!
        toggleAuthorizer.allowNextLock.withLock { $0 = false }
        let intruderClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            callTimeout: .milliseconds(250),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )
        await #expect(throws: FormaError.self) {
            _ = try await intruderClient.connectAndPing()
        }
        #expect(service.isManualOverrideActive == true)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        #expect(harness.lock.withLock { $0.f0Tg } == 3600.0)
        await intruderClient.disconnect()

        // 5. Drop strong reference to Client B WITHOUT calling disconnect() -> deinit synchronously invalidates XPC and restores F0Md = 0!
        clientB = nil
        try await Task.sleep(for: .milliseconds(80))
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .xpcDisconnected)

        listener.invalidate()
        controller.close()
    }

    @Test("QA Regression #2: Concurrent setFanTargetRPM bursts racing against sleep and termination never leave F0Md=1")
    func concurrentSetTargetWithSleepAndTerminationNeverStrandsManualMode() async throws {
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)
        let service = ThermalHelperService(
            hardware: controller,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 5.0,
            watchdogPollInterval: .milliseconds(100)
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            callTimeout: .milliseconds(500),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )
        _ = try await client.connectAndPing()

        // Race 20 concurrent setFanTargetRPM calls directly against handleSystemWillSleep()
        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<20 {
                let rpm = 1500 + idx * 100
                group.addTask {
                    _ = try? await client.setFanTargetRPM(fanIndex: 0, targetRPM: rpm)
                }
                if idx == 8 {
                    group.addTask {
                        service.handleSystemWillSleep()
                    }
                }
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(service.isSleeping == true)
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        // Wake up and race 20 concurrent setFanTargetRPM calls directly against irreversible handleDaemonTermination()
        service.handleSystemDidWake()
        #expect(service.isSleeping == false)

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<20 {
                let rpm = 1800 + idx * 100
                group.addTask {
                    _ = try? await client.setFanTargetRPM(fanIndex: 0, targetRPM: rpm)
                }
                if idx == 10 {
                    group.addTask {
                        service.handleDaemonTermination()
                    }
                }
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(service.isTerminating == true)
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        // Termination gate is irreversible even if wake is signaled afterward
        service.handleSystemDidWake()
        #expect(service.isTerminating == true)
        await #expect(throws: FormaError.self) {
            _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2500)
        }
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        await client.disconnect()
        listener.invalidate()
        controller.close()
    }

    @Test("QA Regression #3: Sensor failure rejects initial admission on 1st call, repeated setFanTargetRPM never resets failure counter, and >=125°C immediately triggers overtemp fallback")
    func sensorAdmissionGateNonResettingFailureCounterAndExtreme125Celsius() async throws {
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)
        let service = ThermalHelperService(
            hardware: controller,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 10.0,
            watchdogPollInterval: .seconds(10), // Disable background ticks to isolate exact call-driven behavior
            emergencyAutoFallbackCelsius: 105.0,
            maxConsecutiveSensorFailures: 3
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        // 1. Initial admission with failing sensors MUST fail immediately on the 1st call (never enter manual blind!)
        harness.lock.withLock { $0.failAllTemperatureReads = true }
        await #expect(throws: FormaError.self) {
            _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2500)
        }
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        // 2. Restore healthy temperature -> admission succeeds and resets consecutiveSensorFailures == 0
        harness.lock.withLock { state in
            state.failAllTemperatureReads = false
            state.tcmz = 56.0
            state.tp01 = 58.0
        }
        _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2500)
        #expect(service.isManualOverrideActive == true)
        #expect(service.consecutiveSensorFailures == 0)

        // 3. Inject sensor failure while already manual: repeated setFanTargetRPM calls MUST NOT reset consecutiveSensorFailures!
        harness.lock.withLock { $0.failAllTemperatureReads = true }
        await #expect(throws: FormaError.self) {
            _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2600) // Failure #1
        }
        #expect(service.consecutiveSensorFailures == 1)
        #expect(service.isManualOverrideActive == true)

        await #expect(throws: FormaError.self) {
            _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2700) // Failure #2
        }
        #expect(service.consecutiveSensorFailures == 2)
        #expect(service.isManualOverrideActive == true)

        await #expect(throws: FormaError.self) {
            _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2800) // Failure #3 -> hits threshold 3, auto-restores!
        }
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .sensorAnomalyOrFailure)

        // 4. Extreme >= 125°C spike on one sensor (Tp01 = 128.5°C while TCMz = 70.0°C) MUST NOT be discarded and MUST trigger immediate .emergencyOverTemperature!
        harness.lock.withLock { state in
            state.failAllTemperatureReads = false
            state.tcmz = 70.0
            state.tp01 = 72.0
        }
        _ = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2600)
        #expect(harness.lock.withLock { $0.f0Md } == 1)

        harness.lock.withLock { $0.tp01 = 128.5 }
        let sampledExtreme = try controller.samplePeakDieTemperatureCelsius()
        #expect(abs(sampledExtreme - 128.5) < 0.1)

        await #expect(throws: FormaError.self) {
            _ = try await client.sendHeartbeat()
        }
        #expect(service.isManualOverrideActive == false)
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        #expect(service.restoreHistory.last?.reason == .emergencyOverTemperature)

        await client.disconnect()
        listener.invalidate()
        controller.close()
    }

    @Test("QA Regression #5: AppleSMCWriteController rejects out-of-bounds fanIndex, fanless FNum=0, F0Mn < 500 floor, and caches absent keys")
    func outOfBoundsFanIndexFanlessAndNegativeMetadataCache() throws {
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)

        // 1. Out-of-bounds fan indices (-1, 8, and 1 when FNum == 1)
        for badIndex in [-1, 1, 8] {
            #expect(throws: FormaError.self) {
                _ = try controller.setFanTargetRPM(fanIndex: badIndex, requestedRPM: 2000)
            }
            #expect(harness.lock.withLock { $0.f0Md } == 0)
        }

        // 2. Unsafe hardware minimum RPM (F0Mn = 300 < 500 absolute safety floor)
        harness.lock.withLock { $0.f0Mn = 300.0 }
        #expect(throws: FormaError.self) {
            _ = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: 2000)
        }
        #expect(harness.lock.withLock { $0.f0Md } == 0)
        harness.lock.withLock { $0.f0Mn = 1000.0 }

        // 3. Fanless machine (FNum = 0)
        harness.lock.withLock { $0.fNum = 0 }
        #expect(throws: FormaError.self) {
            _ = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: 2000)
        }

        // 4. Negative metadata cache: 'Ftst' (absent on M4) is queried via getKeyInfo AT MOST ONCE across 3 restoreSystemAutoControl() calls!
        try controller.restoreSystemAutoControl()
        try controller.restoreSystemAutoControl()
        try controller.restoreSystemAutoControl()
        #expect(harness.lock.withLock { $0.keyInfoQueryCountByName["Ftst"] } == 1)

        controller.close()
    }

    @Test("QA Regression #6: AuditToken caller verifier enforces Hardened Runtime, blocks DYLD/library-validation injection, and blocks get-task-allow on Release Helper")
    func auditTokenCallerAuthorizationAndAntiInjectionPolicies() async throws {
        // 1. Live SecCodeCopyGuestWithAttributes(kSecGuestAttributeAudit) rejects the test runner (bundleID != com.forma.app)
        let harness = SimulatedM4SMCWriteHarness()
        let controller = AppleSMCWriteController(driver: harness.driver)
        let strictLiveVerifier = ThermalHelperCallerVerifier(requiredClientBundleID: "com.forma.app")
        let guardedService = ThermalHelperService(hardware: controller, authorizer: strictLiveVerifier)

        let listener = NSXPCListener.anonymous()
        listener.delegate = guardedService
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let unauthorizedClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            callTimeout: .milliseconds(500),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        await #expect(throws: FormaError.self) {
            _ = try await unauthorizedClient.connectAndPing()
        }
        #expect(guardedService.activeConnectionCount == 0)
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        await unauthorizedClient.disconnect()
        listener.invalidate()
        controller.close()

        // 2. Release Helper (hasGetTaskAllow = false) policy checks
        let releaseAppleHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "ABCDE12345",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aa11",
            hasGetTaskAllow: false
        )

        let validReleaseClient = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.app",
            teamIdentifier: "ABCDE12345",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aa11",
            hasGetTaskAllow: false
        )
        #expect(ThermalHelperCallerVerifier.evaluatePolicy(caller: validReleaseClient, helperSelf: releaseAppleHelper) == .authorized)

        // Missing Hardened Runtime (0x10000) -> MUST reject!
        let nonHardenedClient = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.app",
            teamIdentifier: "ABCDE12345",
            isAdHocSigned: false,
            isHardenedRuntime: false,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aa11"
        )
        #expect(ThermalHelperCallerVerifier.evaluatePolicy(caller: nonHardenedClient, helperSelf: releaseAppleHelper).isAuthorized == false)

        // Caller carrying get-task-allow against Release Helper -> MUST reject!
        let debuggableCallerAgainstReleaseHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.app",
            teamIdentifier: "ABCDE12345",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aa11",
            hasGetTaskAllow: true
        )
        #expect(
            ThermalHelperCallerVerifier.evaluatePolicy(
                caller: debuggableCallerAgainstReleaseHelper,
                helperSelf: releaseAppleHelper
            ).isAuthorized == false
        )

        // Caller carrying disable-library-validation or allow-dyld-environment-variables -> MUST reject even against Debug Helper!
        let debugFormaDevHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: nil,
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: false,
            leafCertificateSHA256Hex: "01d8fb210544ba6e244b5ee779319279e208a79e",
            hasGetTaskAllow: true
        )
        let matchingDebugFormaDevClient = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.app",
            teamIdentifier: nil,
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: false,
            leafCertificateSHA256Hex: "01d8fb210544ba6e244b5ee779319279e208a79e",
            hasGetTaskAllow: true
        )
        #expect(ThermalHelperCallerVerifier.evaluatePolicy(caller: matchingDebugFormaDevClient, helperSelf: debugFormaDevHelper) == .authorized)

        let disableLibValidationCaller = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.app",
            teamIdentifier: nil,
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: false,
            leafCertificateSHA256Hex: "01d8fb210544ba6e244b5ee779319279e208a79e",
            hasGetTaskAllow: true,
            hasDisableLibraryValidation: true
        )
        #expect(ThermalHelperCallerVerifier.evaluatePolicy(caller: disableLibValidationCaller, helperSelf: debugFormaDevHelper).isAuthorized == false)

        let dyldEnvCaller = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.app",
            teamIdentifier: nil,
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: false,
            leafCertificateSHA256Hex: "01d8fb210544ba6e244b5ee779319279e208a79e",
            hasGetTaskAllow: true,
            hasAllowDyldEnvironmentVariables: true
        )
        #expect(ThermalHelperCallerVerifier.evaluatePolicy(caller: dyldEnvCaller, helperSelf: debugFormaDevHelper).isAuthorized == false)
    }

    @Test("FormaThermalModule transitions cleanly across Helper 3-states, suppresses steady-state writes, rejects unstarted setMode, and halts polling even if restore throws")
    func thermalModuleThreeStateSteadyDeduplicationAndRestoreFailureZeroPolling() async throws {
        let smcHarness = SimulatedM4SMCWriteHarness()
        let helperHardware = AppleSMCWriteController(driver: smcHarness.driver)
        let helperService = ThermalHelperService(
            hardware: helperHardware,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 0.25,
            watchdogPollInterval: .milliseconds(35)
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = helperService
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let connectionAttemptCounter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let virtualClientUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 500.0)
        let registrationStateLock = OSAllocatedUnfairLock<HelperDaemonRegistrationState>(initialState: .notRegistered)
        let xpcClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(
                queryStatus: { registrationStateLock.withLock { $0 } },
                register: {
                    registrationStateLock.withLock { current in
                        current = (current == .notRegistered) ? .requiresApproval : .enabled
                    }
                }
            ),
            callTimeout: .milliseconds(400),
            autoProbeBackoffBaseSeconds: 2.0,
            monotonicSeconds: { virtualClientUptime.withLock { $0 } },
            makeConnection: {
                connectionAttemptCounter.withLock { $0 += 1 }
                return NSXPCConnection(listenerEndpoint: endpointBox.endpoint)
            }
        )

        let dynamicBackend = DynamicThermalBackend()
        let eventBus = FormaEventBus()
        let customCurve = try FanCurveProfile(
            id: "custom.studio",
            name: "静音工作室",
            sensorCategory: .cpu,
            points: [
                FanCurvePoint(celsius: 40.0, speedRatio: 0.0),
                FanCurvePoint(celsius: 80.0, speedRatio: 1.0)
            ],
            hysteresisCelsius: 1.0
        )

        let module = FormaThermalModule(
            eventBus: eventBus,
            backend: dynamicBackend,
            helperClient: xpcClient,
            initialCustomCurves: [customCurve],
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(45),
            heartbeatInterval: .milliseconds(60)
        )

        // P1-3: Unstarted module MUST reject setMode(.preset / .customCurve) immediately!
        await #expect(throws: FormaError.self) {
            try await module.setMode(.preset("积极散热"))
        }
        await #expect(throws: FormaError.self) {
            try await module.setMode(.customCurve("custom.studio"))
        }

        try await module.start()

        // State 1: Helper notInstalled & requiresApproval
        #expect(try await module.readSnapshot().helperStatus == .notInstalled)
        let afterRegisterStatus = try await module.registerPrivilegedHelper()
        #expect(afterRegisterStatus == .requiresApproval)

        // State 2: Helper enabled & connected -> steady temperature (80°C -> 4900 RPM) writes F0Tg ONCE, not on every sample!
        registrationStateLock.withLock { $0 = .enabled }
        #expect(await module.helperStatus() == .connected)

        dynamicBackend.lock.withLock { $0.cpuCelsius = 80.0 }
        smcHarness.lock.withLock { $0.writeLog.removeAll() }
        try await module.setMode(.customCurve("custom.studio"))
        let targetWritesAfterActivate = smcHarness.lock.withLock { $0.writeLog.filter { $0.key == "F0Tg" }.count }
        #expect(targetWritesAfterActivate == 1)

        // Let closed-loop sample 4+ times at steady 80°C -> F0Tg write count MUST stay 1 while heartbeats keep Watchdog alive!
        try await Task.sleep(for: .milliseconds(280))
        #expect(helperService.isManualOverrideActive == true)
        #expect(smcHarness.lock.withLock { $0.writeLog.filter { $0.key == "F0Tg" }.count } == 1)

        // State 3: Helper crashes (listener invalidated) -> module reverts to .systemAuto, halts .idle polling, and XPCClient throttles reconnect probes!
        listener.invalidate()
        try await Task.sleep(for: .milliseconds(100))
        let revertedSnap = await module.currentSnapshot()
        #expect(revertedSnap.mode == .systemAuto)
        #expect(revertedSnap.helperStatus == .registeredDisconnected)
        #expect(smcHarness.lock.withLock { $0.f0Md } == 0)

        // Backoff check: repeated currentHelperStatus() calls within 2.0s backoff window do NOT spawn new NSXPCConnections!
        let attemptsAfterCrash = connectionAttemptCounter.withLock { $0 }
        _ = await xpcClient.currentHelperStatus()
        _ = await xpcClient.currentHelperStatus()
        #expect(connectionAttemptCounter.withLock { $0 } == attemptsAfterCrash)

        await module.stop()
        helperHardware.close()

        // P1-3: Even when helperClient.restoreSystemAutoControl() throws an error, FormaThermalModule MUST halt .idle polling!
        let throwingClient = ThrowingRestoreMockHelperClient()
        let resilientBackend = DynamicThermalBackend()
        let resilientModule = FormaThermalModule(
            backend: resilientBackend,
            helperClient: throwingClient,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(35),
            heartbeatInterval: .milliseconds(50)
        )
        try await resilientModule.start()
        try await resilientModule.setMode(.preset("积极散热"))
        try await Task.sleep(for: .milliseconds(80))

        await #expect(throws: FormaError.self) {
            try await resilientModule.restoreSystemAutoControl()
        }
        #expect(await resilientModule.currentSnapshot().mode == .systemAuto)
        try await Task.sleep(for: .milliseconds(25))
        let settledCount = resilientBackend.lock.withLock { $0.sampleCount }
        try await Task.sleep(for: .milliseconds(120))
        #expect(resilientBackend.lock.withLock { $0.sampleCount } == settledCount)

        await resilientModule.stop()
    }

    @Test("SMCDataDecoder.encodeWriteBytes round-trips flt, fpe2, ui8, and ui16 and rejects NaN/Inf/mismatched sizes")
    func smcWriteByteEncoderRoundTripsAllFormats() {
        for rpm in [1000.0, 2450.5, 4900.0] {
            let fltBytes = SMCDataDecoder.encodeWriteBytes(value: rpm, dataType: "flt ", dataSize: 4)
            #expect(fltBytes?.count == 4)
            let decodedFlt = fltBytes.flatMap { SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: $0) }
            #expect(abs((decodedFlt ?? 0) - rpm) < 0.01)

            let fpe2Bytes = SMCDataDecoder.encodeWriteBytes(value: rpm, dataType: "fpe2", dataSize: 2)
            #expect(fpe2Bytes?.count == 2)
            let decodedFpe2 = fpe2Bytes.flatMap { SMCDataDecoder.decodeDouble(dataType: "fpe2", bytes: $0) }
            #expect(abs((decodedFpe2 ?? 0) - rpm) <= 0.25)
        }

        #expect(SMCDataDecoder.encodeWriteBytes(value: 1.0, dataType: "ui8 ", dataSize: 1) == [0x01])
        #expect(SMCDataDecoder.encodeWriteBytes(value: 0.0, dataType: "ui8 ", dataSize: 1) == [0x00])
        #expect(SMCDataDecoder.encodeWriteBytes(value: 2000.0, dataType: "ui16", dataSize: 2) == [0x07, 0xD0])

        #expect(SMCDataDecoder.encodeWriteBytes(value: .nan, dataType: "flt ", dataSize: 4) == nil)
        #expect(SMCDataDecoder.encodeWriteBytes(value: .infinity, dataType: "flt ", dataSize: 4) == nil)
        #expect(SMCDataDecoder.encodeWriteBytes(value: 1000.0, dataType: "flt ", dataSize: 2) == nil)
        #expect(SMCDataDecoder.encodeWriteBytes(value: -1.0, dataType: "ui8 ", dataSize: 1) == nil)
    }

    @Test("FormaThermalModule immediately restores Helper F0Md=0 and updates snapshot.mode=.systemAuto upon sleep and stop()")
    func moduleSleepAndStopRestoreAutoControl() async throws {
        let smcHarness = SimulatedM4SMCWriteHarness()
        let helperHardware = AppleSMCWriteController(driver: smcHarness.driver)
        let helperService = ThermalHelperService(
            hardware: helperHardware,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 5.0,
            watchdogPollInterval: .milliseconds(50)
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = helperService
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let xpcClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        let sleepCenter = NotificationCenter()
        let backend = DynamicThermalBackend()
        backend.lock.withLock { $0.cpuCelsius = 65.0 }

        let module = FormaThermalModule(
            backend: backend,
            helperClient: xpcClient,
            sleepWakeCenter: sleepCenter,
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(50),
            heartbeatInterval: .milliseconds(60),
            wakeRecoveryDelay: .milliseconds(25)
        )

        try await module.start()
        try await module.setMode(.preset("积极散热"))
        #expect(smcHarness.lock.withLock { $0.f0Md } == 1)

        // 1. System willSleep -> module immediately restores auto control (F0Md = 0) AND updates snapshot.mode == .systemAuto
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(60))
        #expect(smcHarness.lock.withLock { $0.f0Md } == 0)
        #expect(await module.currentSnapshot().mode == .systemAuto)

        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(60))

        // 2. Re-enter preset, then call module.stop() -> immediately restores auto control (F0Md = 0)
        try await module.setMode(.preset("高负载开发"))
        #expect(smcHarness.lock.withLock { $0.f0Md } == 1)
        await module.stop()
        #expect(smcHarness.lock.withLock { $0.f0Md } == 0)
        #expect(await module.currentSnapshot().mode == .systemAuto)

        listener.invalidate()
        helperHardware.close()
    }

    @Test("AppleSMCWriteController tolerates asynchronous M4 firmware apply delay on both manual write and auto restore, while still rolling back true mismatches")
    func asyncM4FirmwareSettleWindowAndPersistentMismatchRollback() throws {
        let harness = SimulatedM4SMCWriteHarness()
        harness.lock.withLock { $0.asyncSettleReadDelayPerWrite = 3 }

        let controller = AppleSMCWriteController(
            driver: harness.driver,
            readBackPollIntervalSeconds: 0.005,
            maxReadBackAttempts: 8
        )

        // Manual activation succeeds after asynchronous firmware apply settles within window
        let clamped = try controller.setFanTargetRPM(fanIndex: 0, requestedRPM: 3600)
        #expect(clamped.effectiveRPM == 3600)
        #expect(harness.lock.withLock { $0.f0Md } == 1)
        #expect(harness.lock.withLock { $0.f0Tg } == 3600.0)

        // Auto restore also tolerates asynchronous F0Md=0 settle delay without throwing -21
        try controller.restoreSystemAutoControl()
        #expect(harness.lock.withLock { $0.f0Md } == 0)

        // When firmware settle exceeds maxReadBackAttempts, controller throws -12 and rolls back F0Md=0
        harness.lock.withLock { $0.asyncSettleReadDelayPerWrite = 20 }
        let strictController = AppleSMCWriteController(
            driver: harness.driver,
            readBackPollIntervalSeconds: 0.005,
            maxReadBackAttempts: 3
        )
        #expect(throws: FormaError.self) {
            _ = try strictController.setFanTargetRPM(fanIndex: 0, requestedRPM: 4100)
        }
        harness.lock.withLock { state in
            state.asyncSettleReadDelayPerWrite = 0
        }
        // Rollback explicitly wrote F0Md=0 as the last operation
        #expect(harness.lock.withLock { $0.writeLog.last?.key == "F0Md" && $0.writeLog.last?.decodedValue == 0.0 })

        strictController.close()
        controller.close()
    }

    @Test("Fixed RPM mode enforces [F0Mn, F0Mx] clamping, holds steady with 0 redundant writes, overrides to F0Mx at >=100°C, and restores F0Md=0 on stop")
    func fixedRPMModeClampingEmergencyProtectionAndRestore() async throws {
        let smcHarness = SimulatedM4SMCWriteHarness()
        let helperHardware = AppleSMCWriteController(driver: smcHarness.driver)
        let helperService = ThermalHelperService(
            hardware: helperHardware,
            authorizer: AllowAllTestAuthorizer(),
            watchdogTimeoutSeconds: 5.0,
            watchdogPollInterval: .milliseconds(50)
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = helperService
        listener.resume()
        let endpointBox = SendableXPCEndpoint(endpoint: listener.endpoint)

        let xpcClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        let backend = DynamicThermalBackend()
        backend.lock.withLock { state in
            state.cpuCelsius = 52.0
            state.currentRPM = 1000
        }

        let virtualUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 1000.0)
        let module = FormaThermalModule(
            backend: backend,
            helperClient: xpcClient,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(45),
            heartbeatInterval: .milliseconds(60),
            monotonicSeconds: { virtualUptime.withLock { $0 } }
        )

        try await module.start()

        // 1. Unsafe low fixed RPM (0 RPM) is hard-clamped to F0Mn (1000 RPM)
        try await module.setMode(.fixedRPM(0))
        #expect(await module.currentSnapshot().mode == .fixedRPM(1000))
        #expect(smcHarness.lock.withLock { $0.f0Md } == 1)
        #expect(smcHarness.lock.withLock { $0.f0Tg } == 1000.0)

        // 2. Setting constant 2200 RPM when already at 2200 RPM writes ONCE and stays steady with 0 redundant F0Tg rewrites
        backend.lock.withLock { $0.currentRPM = 2200 }
        smcHarness.lock.withLock { $0.writeLog.removeAll() }
        try await module.setMode(.fixedRPM(2200))
        #expect(await module.currentSnapshot().mode == .fixedRPM(2200))
        #expect(smcHarness.lock.withLock { $0.f0Tg } == 2200.0)
        let writesAfterSet = smcHarness.lock.withLock { $0.writeLog.filter { $0.key == "F0Tg" }.count }
        #expect(writesAfterSet == 1)

        virtualUptime.withLock { $0 += 5.0 }
        try await Task.sleep(for: .milliseconds(160))
        #expect(smcHarness.lock.withLock { $0.writeLog.filter { $0.key == "F0Tg" }.count } == 1)

        // 3. Emergency overheat (>=100°C) during fixed low-speed mode immediately forces F0Mx (4900 RPM)!
        backend.lock.withLock { $0.cpuCelsius = 101.0 }
        try await Task.sleep(for: .milliseconds(120))
        #expect(smcHarness.lock.withLock { $0.f0Tg } == 4900.0)

        // 4. Cooling safely below 95°C release hysteresis smoothly ramps down from 4900 RPM (capped per step, no jarring drop!)
        backend.lock.withLock { $0.cpuCelsius = 88.0 }
        virtualUptime.withLock { $0 += 2.0 }
        try await Task.sleep(for: .milliseconds(120))
        let postEmergencyTarget = smcHarness.lock.withLock { $0.f0Tg }
        #expect(postEmergencyTarget < 4900.0)
        #expect(postEmergencyTarget >= 4900.0 - Float(ThermalSmoothingProfile.balanced.maxStepDownRPM) - 1.0)

        // 5. stop() unconditionally restores native SMC automatic control (F0Md = 0)
        await module.stop()
        #expect(smcHarness.lock.withLock { $0.f0Md } == 0)

        listener.invalidate()
        helperHardware.close()
    }

    @Test("Same-signer Helper upgrade detection accepts valid same-team replacement, rejects tampered/cross-team binaries, and triggers clean self-exit reload")
    func sameSignerHelperUpgradeDetectionAndCleanReload() async throws {
        let bootHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "TEAM123456",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aaaa"
        )
        let validNewHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "TEAM123456",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aaaa"
        )
        #expect(ThermalHelperCallerVerifier.isValidSameSignerUpgrade(runningAtBoot: bootHelper, onDiskReplacement: validNewHelper) == true)

        let wrongTeamHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "EVILTEAM00",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "bbbb"
        )
        #expect(ThermalHelperCallerVerifier.isValidSameSignerUpgrade(runningAtBoot: bootHelper, onDiskReplacement: wrongTeamHelper) == false)

        let tamperedHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "TEAM123456",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: false,
            passesAppleAnchorRequirement: false,
            leafCertificateSHA256Hex: "aaaa"
        )
        #expect(ThermalHelperCallerVerifier.isValidSameSignerUpgrade(runningAtBoot: bootHelper, onDiskReplacement: tamperedHelper) == false)

        let nonHardenedHelper = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "TEAM123456",
            isAdHocSigned: false,
            isHardenedRuntime: false,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aaaa"
        )
        #expect(ThermalHelperCallerVerifier.isValidSameSignerUpgrade(runningAtBoot: bootHelper, onDiskReplacement: nonHardenedHelper) == false)

        // Release boot Helper MUST reject a debuggable (get-task-allow) replacement binary
        let debuggableReplacement = CodeSignatureIdentitySnapshot(
            bundleIdentifier: "com.forma.thermal-helper",
            teamIdentifier: "TEAM123456",
            isAdHocSigned: false,
            isHardenedRuntime: true,
            isSignatureValid: true,
            passesAppleAnchorRequirement: true,
            leafCertificateSHA256Hex: "aaaa",
            hasGetTaskAllow: true
        )
        #expect(ThermalHelperCallerVerifier.isValidSameSignerUpgrade(runningAtBoot: bootHelper, onDiskReplacement: debuggableReplacement) == false)

        // End-to-end XPC client upgrade retry:
        // Connection #1 hits an old Helper that triggers `.staleHelperNeedsReload` & disconnects (invoking interruptionHandler).
        // `connectAndPing()` MUST still execute its single post-reload retry and connect cleanly to Connection #2!
        let selfUpgradeExitCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let staleAuthorizer = StaleOnceTestAuthorizer()

        let harness1 = SimulatedM4SMCWriteHarness()
        let controller1 = AppleSMCWriteController(driver: harness1.driver)
        let oldService = ThermalHelperService(
            hardware: controller1,
            authorizer: staleAuthorizer,
            onSelfUpgradeExitRequested: {
                selfUpgradeExitCount.withLock { $0 += 1 }
            }
        )
        let oldListener = NSXPCListener.anonymous()
        oldListener.delegate = oldService
        oldListener.resume()
        let oldEndpoint = SendableXPCEndpoint(endpoint: oldListener.endpoint)

        let harness2 = SimulatedM4SMCWriteHarness()
        let controller2 = AppleSMCWriteController(driver: harness2.driver)
        let newService = ThermalHelperService(
            hardware: controller2,
            authorizer: AllowAllTestAuthorizer()
        )
        let newListener = NSXPCListener.anonymous()
        newListener.delegate = newService
        newListener.resume()
        let newEndpoint = SendableXPCEndpoint(endpoint: newListener.endpoint)

        let dialAttempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: {
                let attempt = dialAttempts.withLock { count -> Int in
                    count += 1
                    return count
                }
                let ep = attempt == 1 ? oldEndpoint.endpoint : newEndpoint.endpoint
                return NSXPCConnection(listenerEndpoint: ep)
            }
        )

        let reply = try await client.connectAndPing()
        #expect(reply.isReachable == true)
        #expect(reply.fanCount == 1)
        #expect(selfUpgradeExitCount.withLock { $0 } == 1)
        #expect(dialAttempts.withLock { $0 } == 2)

        await client.disconnect()
        oldListener.invalidate()
        newListener.invalidate()
        controller1.close()
        controller2.close()
    }
}

private struct StaleOnceTestAuthorizer: XPCConnectionAuthorizing {
    func authorize(connection: NSXPCConnection) -> CallerAuthorizationDecision {
        .staleHelperNeedsReload(reason: "Simulated same-signer binary upgrade on disk")
    }
}
