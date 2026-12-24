import FormaCore
import FormaThermal
import FormaThermalHelperCore
import Foundation
import IOKit
import os
import Testing

// MARK: - Dual-Fan Simulated AppleSMC Harness

private final class DualFanSMCHarness: Sendable {
    struct FanState: Sendable {
        var mode: UInt8 = 0
        var target: Float = 1200.0
        var current: Float = 1200.0
        var minRPM: Float
        var maxRPM: Float
        var pendingMode: UInt8?
        var pendingModeReads = 0
        var pendingTarget: Float?
        var pendingTargetReads = 0
        var failModeWritesRemaining = 0
        var alwaysFailModeWrite = false
        var stickModeAtOneOnRead = false
        var modeWriteCount = 0
        var targetWriteCount = 0
    }

    struct State: Sendable {
        var nextConnID: io_connect_t = 900
        var activeConnID: io_connect_t = 0
        var fNum: UInt8 = 2
        var fans: [FanState] = [
            FanState(mode: 0, target: 1200.0, current: 1200.0, minRPM: 1200.0, maxRPM: 4900.0),
            FanState(mode: 0, target: 1500.0, current: 1500.0, minRPM: 1500.0, maxRPM: 5600.0)
        ]
        var tcmz: Float = 54.0
        var tp01: Float = 56.0
        var asyncSettleReadDelayPerWrite = 0
        var eventLog: [String] = []
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    var driver: SMCWriteDriver {
        SMCWriteDriver(
            openConnection: { [lock] in
                lock.withLock { state in
                    state.nextConnID += 1
                    state.activeConnID = state.nextConnID
                    return (KERN_SUCCESS, state.activeConnID)
                }
            },
            closeConnection: { [lock] conn in
                lock.withLock { state in
                    if state.activeConnID == conn {
                        state.activeConnID = 0
                    }
                    return KERN_SUCCESS
                }
            },
            callStruct: { [lock] conn, req in
                guard SMCWriteSelector.isAllowedSubcommand(req.data8, keyCode: req.key) else {
                    return (kIOReturnNotPermitted, SMCParamStruct())
                }

                return lock.withLock { state in
                    guard conn != 0, conn == state.activeConnID else {
                        return (kIOReturnNotOpen, SMCParamStruct())
                    }

                    let keyName = SMCDataDecoder.fourCCString(req.key)
                    var out = SMCParamStruct()
                    out.result = 0

                    func parseFanKey(_ name: String) -> (index: Int, suffix: String)? {
                        guard name.count == 4, name.hasPrefix("F") else { return nil }
                        let chars = Array(name)
                        guard let idx = Int(String(chars[1])), idx >= 0, idx < state.fans.count else {
                            return nil
                        }
                        return (idx, String(chars[2...3]))
                    }

                    switch req.data8 {
                    case SMCWriteSelector.getKeyInfo:
                        if keyName == "FNum" {
                            out.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: SMCDataDecoder.fourCC("ui8 "), dataAttributes: 0x80)
                        } else if keyName == "TCMz" || keyName == "Tp01" {
                            out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("flt "), dataAttributes: 0x85)
                        } else if let (_, suffix) = parseFanKey(keyName) {
                            switch suffix {
                            case "Md":
                                out.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: SMCDataDecoder.fourCC("ui8 "), dataAttributes: 0xD0)
                            case "Tg":
                                out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("flt "), dataAttributes: 0xD4)
                            case "Ac", "Mn", "Mx":
                                out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("flt "), dataAttributes: 0x84)
                            default:
                                out.result = 132
                            }
                        } else {
                            out.result = 132
                        }

                    case SMCWriteSelector.readKey:
                        if keyName == "FNum" {
                            out.setBytes([state.fNum])
                        } else if keyName == "TCMz" {
                            if let bytes = SMCDataDecoder.encodeWriteBytes(value: Double(state.tcmz), dataType: "flt ", dataSize: 4) {
                                out.setBytes(bytes)
                            }
                        } else if keyName == "Tp01" {
                            if let bytes = SMCDataDecoder.encodeWriteBytes(value: Double(state.tp01), dataType: "flt ", dataSize: 4) {
                                out.setBytes(bytes)
                            }
                        } else if let (idx, suffix) = parseFanKey(keyName) {
                            switch suffix {
                            case "Md":
                                if state.fans[idx].stickModeAtOneOnRead {
                                    state.fans[idx].mode = 1
                                } else if let pending = state.fans[idx].pendingMode {
                                    if state.fans[idx].pendingModeReads > 0 {
                                        state.fans[idx].pendingModeReads -= 1
                                    } else {
                                        state.fans[idx].mode = pending
                                        state.fans[idx].pendingMode = nil
                                        if pending == 0 {
                                            state.fans[idx].target = state.fans[idx].minRPM
                                            state.fans[idx].pendingTarget = nil
                                            state.fans[idx].pendingTargetReads = 0
                                        }
                                    }
                                }
                                state.eventLog.append("read:\(keyName)=\(state.fans[idx].mode)")
                                out.setBytes([state.fans[idx].mode])

                            case "Tg":
                                if let pending = state.fans[idx].pendingTarget {
                                    if state.fans[idx].pendingTargetReads > 0 {
                                        state.fans[idx].pendingTargetReads -= 1
                                    } else {
                                        state.fans[idx].target = pending
                                        state.fans[idx].pendingTarget = nil
                                    }
                                }
                                if let bytes = SMCDataDecoder.encodeWriteBytes(value: Double(state.fans[idx].target), dataType: "flt ", dataSize: 4) {
                                    out.setBytes(bytes)
                                }

                            case "Mn":
                                if let bytes = SMCDataDecoder.encodeWriteBytes(value: Double(state.fans[idx].minRPM), dataType: "flt ", dataSize: 4) {
                                    out.setBytes(bytes)
                                }

                            case "Mx":
                                if let bytes = SMCDataDecoder.encodeWriteBytes(value: Double(state.fans[idx].maxRPM), dataType: "flt ", dataSize: 4) {
                                    out.setBytes(bytes)
                                }

                            case "Ac":
                                if let bytes = SMCDataDecoder.encodeWriteBytes(value: Double(state.fans[idx].current), dataType: "flt ", dataSize: 4) {
                                    out.setBytes(bytes)
                                }

                            default:
                                out.result = 132
                            }
                        } else {
                            out.result = 132
                        }

                    case SMCWriteSelector.writeKey:
                        let rawSlice = req.prefixBytes(Int(req.keyInfo.dataSize))
                        guard let (idx, suffix) = parseFanKey(keyName) else {
                            out.result = 132
                            break
                        }
                        switch suffix {
                        case "Md":
                            guard let byte = rawSlice.first else {
                                out.result = 1
                                break
                            }
                            state.fans[idx].modeWriteCount += 1
                            state.eventLog.append("write:\(keyName)=\(byte)")
                            if byte == 0 {
                                if state.fans[idx].alwaysFailModeWrite {
                                    out.result = 134
                                    break
                                }
                                if state.fans[idx].failModeWritesRemaining > 0 {
                                    state.fans[idx].failModeWritesRemaining -= 1
                                    out.result = 134
                                    break
                                }
                            }
                            if state.asyncSettleReadDelayPerWrite > 0 {
                                state.fans[idx].pendingMode = byte
                                state.fans[idx].pendingModeReads = state.asyncSettleReadDelayPerWrite
                            } else {
                                state.fans[idx].mode = byte
                                if byte == 0 {
                                    state.fans[idx].target = state.fans[idx].minRPM
                                }
                            }

                        case "Tg":
                            guard let decoded = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: rawSlice) else {
                                out.result = 1
                                break
                            }
                            state.fans[idx].targetWriteCount += 1
                            state.eventLog.append("write:\(keyName)=\(Int(decoded))")
                            if state.asyncSettleReadDelayPerWrite > 0 {
                                state.fans[idx].pendingTarget = Float(decoded)
                                state.fans[idx].pendingTargetReads = state.asyncSettleReadDelayPerWrite
                            } else {
                                state.fans[idx].target = Float(decoded)
                            }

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

private struct AllowAllAuthorizer: XPCConnectionAuthorizing {
    func authorize(connection: NSXPCConnection) -> CallerAuthorizationDecision {
        .authorized
    }
}

private struct SendableListenerEndpoint: @unchecked Sendable {
    let endpoint: NSXPCListenerEndpoint
}

// MARK: - Hanging XPC Server Stub (Never Replies)

private final class NeverReplyingHelperEndpoint: NSObject, FormaThermalHelperXPCProtocol, Sendable {
    func setFanTargetRPM(
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {}

    func restoreSystemAutoControl(
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {}

    func heartbeat(
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {}

    func pingStatus(
        withReply reply: @escaping @Sendable (Bool, Bool, Int, String) -> Void
    ) {}
}

private final class HangingListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    let acceptedConnectionCount = OSAllocatedUnfairLock<Int>(initialState: 0)
    private let endpoint = NeverReplyingHelperEndpoint()

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        acceptedConnectionCount.withLock { $0 += 1 }
        newConnection.exportedInterface = NSXPCInterface(with: FormaThermalHelperXPCProtocol.self)
        newConnection.exportedObject = endpoint
        newConnection.resume()
        return true
    }
}

// MARK: - Multi-Fan Module Backend & Helper Stub

private final class MultiFanBackend: ThermalHardwareBackend, Sendable {
    struct State: Sendable {
        var fans: [FanReading]
        var cpuCelsius: Double = 60.0
    }

    let lock: OSAllocatedUnfairLock<State>

    init(fans: [FanReading]) {
        self.lock = OSAllocatedUnfairLock(initialState: State(fans: fans))
    }

    func readFanCount() -> Int? {
        lock.withLock { $0.fans.count }
    }

    func sampleRawState() -> RawThermalHardwareSample {
        lock.withLock { state in
            RawThermalHardwareSample(
                smcConnected: true,
                fanCount: state.fans.count,
                fans: state.fans,
                sensors: [
                    ThermalSensorReading(
                        id: "smc:Tp01",
                        label: "CPU 性能核探头 01 (Tp01)",
                        celsius: state.cpuCelsius,
                        category: .cpu,
                        source: .smc,
                        rawKey: "Tp01",
                        isPrimaryRepresentative: true
                    )
                ],
                iohidSensorCount: 0,
                thermalPressure: .nominal
            )
        }
    }

    func close() {}
}

private actor RecordingHelperClient: ThermalHelperControlling {
    var writes: [(fanIndex: Int, targetRPM: Int)] = []
    var restoreCount = 0

    func clearWrites() {
        writes.removeAll()
    }

    func currentHelperStatus() async -> HelperStatus { .connected }
    func registerDaemon() async throws -> HelperStatus { .connected }

    func connectAndPing() async throws -> ThermalHelperPingReply {
        ThermalHelperPingReply(isReachable: true, isManualOverrideActive: false, fanCount: 2, helperVersion: "1.0.0")
    }

    func setFanTargetRPM(fanIndex: Int, targetRPM: Int) async throws -> Int {
        writes.append((fanIndex: fanIndex, targetRPM: targetRPM))
        return targetRPM
    }

    func restoreSystemAutoControl() async throws {
        restoreCount += 1
    }

    func sendHeartbeat() async throws -> ThermalHelperHeartbeatReply {
        ThermalHelperHeartbeatReply(accepted: true, isManualOverrideActive: true)
    }

    func disconnect() async {}
    func setDisconnectHandler(_ handler: (@Sendable () -> Void)?) async {}
}

// MARK: - THRM-010 Regression Suite

@Suite("THRM-010 Multi-Fan Fallback, Heartbeat Coexistence, XPC Cancellation & Preset IDs")
struct ThermalMultiFanAndCancellationTests {
    @Test("Multi-fan restore continues past Fan 0 failure, skips already-restored fans on retry, and aggregates errors")
    func multiFanRestoreContinuesAndDeduplicatesRetries() throws {
        let harness = DualFanSMCHarness()
        let controller = AppleSMCWriteController(
            driver: harness.driver,
            readBackPollIntervalSeconds: 0.005,
            maxReadBackAttempts: 4
        )

        // Case A: Fan 0 always fails F0Md=0 write; Fan 1 succeeds.
        // Fan 1 MUST still be restored and MUST NOT be overwritten again on retries #2 and #3!
        harness.lock.withLock { state in
            state.fans[0].mode = 1
            state.fans[1].mode = 1
            state.fans[0].alwaysFailModeWrite = true
        }

        var caughtError: Error?
        do {
            try controller.restoreSystemAutoControl()
        } catch {
            caughtError = error
        }

        let afterPartialFailure = harness.lock.withLock { $0 }
        #expect(caughtError != nil)
        #expect(caughtError?.localizedDescription.contains("F0Md") == true)
        #expect(afterPartialFailure.fans[1].mode == 0)
        #expect(afterPartialFailure.fans[1].modeWriteCount == 1)
        #expect(afterPartialFailure.fans[0].modeWriteCount == 3)

        // Case B: Fan 0 fails write AND Fan 1 stays stuck at 1 on readback -> aggregated error reports BOTH fans!
        harness.lock.withLock { state in
            state.fans[0].mode = 1
            state.fans[1].mode = 1
            state.fans[0].modeWriteCount = 0
            state.fans[1].modeWriteCount = 0
            state.fans[0].alwaysFailModeWrite = true
            state.fans[1].stickModeAtOneOnRead = true
        }

        var aggregatedError: Error?
        do {
            try controller.restoreSystemAutoControl()
        } catch {
            aggregatedError = error
        }

        let aggregatedMessage = aggregatedError?.localizedDescription ?? ""
        #expect(aggregatedMessage.contains("F0Md"))
        #expect(aggregatedMessage.contains("F1Md"))

        // Case C: Fan 0 fails only on attempt #1, Fan 1 succeeds on attempt #1 -> attempt #2 retries ONLY Fan 0 and succeeds!
        harness.lock.withLock { state in
            state.fans[0].mode = 1
            state.fans[1].mode = 1
            state.fans[0].modeWriteCount = 0
            state.fans[1].modeWriteCount = 0
            state.fans[0].alwaysFailModeWrite = false
            state.fans[0].failModeWritesRemaining = 1
            state.fans[1].stickModeAtOneOnRead = false
        }

        try controller.restoreSystemAutoControl()
        let afterTransientRetry = harness.lock.withLock { $0 }
        #expect(afterTransientRetry.fans[0].mode == 0)
        #expect(afterTransientRetry.fans[1].mode == 0)
        #expect(afterTransientRetry.fans[0].modeWriteCount == 2)
        #expect(afterTransientRetry.fans[1].modeWriteCount == 1)

        // Case D: Both fans settling asynchronously share a single settle loop (write F0Md=0 & F1Md=0 before polling finishes!)
        harness.lock.withLock { state in
            state.fans[0].mode = 1
            state.fans[1].mode = 1
            state.asyncSettleReadDelayPerWrite = 3
            state.eventLog.removeAll()
        }

        try controller.restoreSystemAutoControl()
        let log = harness.lock.withLock { $0.eventLog }
        let writeF0Index = try #require(log.firstIndex(of: "write:F0Md=0"))
        let writeF1Index = try #require(log.firstIndex(of: "write:F1Md=0"))
        let firstReadF0Index = try #require(log.firstIndex(where: { $0.hasPrefix("read:F0Md=") }))
        #expect(writeF0Index < firstReadF0Index)
        #expect(writeF1Index < firstReadF0Index)
        #expect(harness.lock.withLock { $0.fans[0].mode == 0 && $0.fans[1].mode == 0 })

        controller.close()
    }

    @Test("Dual-fan slow settle writes coexist with Watchdog heartbeats without starving transactionQueue")
    func dualFanWritesAndHeartbeatCoexistWithoutWatchdogStarvation() async throws {
        let harness = DualFanSMCHarness()
        let controller = AppleSMCWriteController(
            driver: harness.driver,
            readBackPollIntervalSeconds: 0.02,
            maxReadBackAttempts: 24
        )

        // Tight 320ms Watchdog timeout: if heartbeats were blocked behind dual-fan settle writes (~600ms total),
        // Watchdog would fire .heartbeatTimeout and revoke manual override!
        let service = ThermalHelperService(
            hardware: controller,
            authorizer: AllowAllAuthorizer(),
            watchdogTimeoutSeconds: 0.32,
            watchdogPollInterval: .milliseconds(30)
        )

        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let endpointBox = SendableListenerEndpoint(endpoint: listener.endpoint)

        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            callTimeout: .seconds(5),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        // Step 1: Quickly enter manual mode on Fan 0.
        let initial = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2000)
        #expect(initial == 2000)
        #expect(service.isManualOverrideActive == true)

        // Step 2: Enable async settle delay (14 polls * 20ms ≈ 280-300ms per fan write -> ~600ms for both fans > 320ms Watchdog!).
        harness.lock.withLock { $0.asyncSettleReadDelayPerWrite = 14 }

        let clock = ContinuousClock()
        let maxHeartbeatLatency = OSAllocatedUnfairLock<Duration>(initialState: .zero)
        let heartbeatSuccesses = OSAllocatedUnfairLock<Int>(initialState: 0)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let f0 = try await client.setFanTargetRPM(fanIndex: 0, targetRPM: 2800)
                #expect(f0 == 2800)
                let f1 = try await client.setFanTargetRPM(fanIndex: 1, targetRPM: 3400)
                #expect(f1 == 3400)
            }

            group.addTask {
                for _ in 0..<7 {
                    try await Task.sleep(for: .milliseconds(75))
                    let start = clock.now
                    let reply = try await client.sendHeartbeat()
                    let elapsed = clock.now - start
                    #expect(reply.accepted == true)
                    #expect(reply.isManualOverrideActive == true)
                    maxHeartbeatLatency.withLock { current in
                        if elapsed > current {
                            current = elapsed
                        }
                    }
                    heartbeatSuccesses.withLock { $0 += 1 }
                }
            }

            try await group.waitForAll()
        }

        #expect(heartbeatSuccesses.withLock { $0 } == 7)
        #expect(maxHeartbeatLatency.withLock { $0 } < .milliseconds(220))
        #expect(service.isManualOverrideActive == true)
        #expect(service.restoreHistory.isEmpty)
        let finalState = harness.lock.withLock { $0 }
        #expect(finalState.fans[0].target == 2800.0)
        #expect(finalState.fans[1].target == 3400.0)

        await client.disconnect()
        listener.invalidate()
        controller.close()
    }

    @Test("Multi-fan fixedRPM clamps each fan to its own bounds, stays order-independent, and avoids steady-state drift")
    func multiFanFixedRPMMappingAndEnvelopeConsistency() async throws {
        // Fan 0: [1200, 4900], Fan 1: [1500, 5600]
        let backend = MultiFanBackend(fans: [
            FanReading(index: 0, currentRPM: 1400, minimumSafeRPM: 1200, maximumSafeRPM: 4900),
            FanReading(index: 1, currentRPM: 1600, minimumSafeRPM: 1500, maximumSafeRPM: 5600)
        ])
        let helper = RecordingHelperClient()
        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .seconds(60),
            heartbeatInterval: .seconds(60)
        )

        try await module.start()

        // 1. Unsafe low 0 RPM clamps per fan (1200, 1500) and canonicalFixedRPM = 1200 (union min, never 0!)
        try await module.setMode(.fixedRPM(0))
        #expect(await module.currentSnapshot().mode == .fixedRPM(1200))
        let lowWrites = await helper.writes
        #expect(lowWrites.count == 2)
        #expect(lowWrites[0].fanIndex == 0 && lowWrites[0].targetRPM == 1200)
        #expect(lowWrites[1].fanIndex == 1 && lowWrites[1].targetRPM == 1500)

        // Steady-state sample triggers 0 rewrites and preserves both fans
        await helper.clearWrites()
        _ = try await module.readSnapshot()
        #expect(await helper.writes.isEmpty)

        // 2. Requested 5200 RPM (above F0Mx=4900, within F1=[1500, 5600]):
        //    canonicalFixedRPM MUST stay 5200 (NOT truncated to F0Mx=4900!), so steady-state tick never drags Fan 1 down!
        await helper.clearWrites()
        try await module.setMode(.fixedRPM(5200))
        #expect(await module.currentSnapshot().mode == .fixedRPM(5200))
        let midHighWrites = await helper.writes
        #expect(midHighWrites.count == 2)
        #expect(midHighWrites[0].fanIndex == 0 && midHighWrites[0].targetRPM == 4900)
        #expect(midHighWrites[1].fanIndex == 1 && midHighWrites[1].targetRPM == 5200)

        await helper.clearWrites()
        let steadySnap = try await module.readSnapshot()
        #expect(await helper.writes.isEmpty)
        #expect(steadySnap.fans[0].targetRPM == 4900)
        #expect(steadySnap.fans[1].targetRPM == 5200)

        // 3. Reversed fan order produces the EXACT same canonicalFixedRPM and per-fan targets
        let reversedBackend = MultiFanBackend(fans: [
            FanReading(index: 1, currentRPM: 1600, minimumSafeRPM: 1500, maximumSafeRPM: 5600),
            FanReading(index: 0, currentRPM: 1400, minimumSafeRPM: 1200, maximumSafeRPM: 4900)
        ])
        let reversedHelper = RecordingHelperClient()
        let reversedModule = FormaThermalModule(
            backend: reversedBackend,
            helperClient: reversedHelper,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .seconds(60),
            heartbeatInterval: .seconds(60)
        )
        try await reversedModule.start()
        try await reversedModule.setMode(.fixedRPM(5200))
        #expect(await reversedModule.currentSnapshot().mode == .fixedRPM(5200))
        let reversedWrites = await reversedHelper.writes
        #expect(reversedWrites.contains(where: { $0.fanIndex == 0 && $0.targetRPM == 4900 }))
        #expect(reversedWrites.contains(where: { $0.fanIndex == 1 && $0.targetRPM == 5200 }))
        await reversedModule.stop()

        // 4. Corrupt minimum RPM on Fan 1 (< 500) fails fast BEFORE writing Fan 0
        await helper.clearWrites()
        backend.lock.withLock { state in
            state.fans[1] = FanReading(index: 1, currentRPM: 1600, minimumSafeRPM: 300, maximumSafeRPM: 5600)
        }
        await #expect(throws: FormaError.self) {
            try await module.setMode(.fixedRPM(2500))
        }
        #expect(await helper.writes.isEmpty)

        await module.stop()
    }

    @Test("invokeXPC cancels immediately with CancellationError instead of waiting for 5s timeout")
    func invokeXPCCancelsImmediatelyWithoutWaitingFiveSeconds() async {
        let delegate = HangingListenerDelegate()
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        let endpointBox = SendableListenerEndpoint(endpoint: listener.endpoint)

        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            callTimeout: .seconds(5),
            makeConnection: { NSXPCConnection(listenerEndpoint: endpointBox.endpoint) }
        )

        let clock = ContinuousClock()

        // Case 1: Cancel in-flight hung XPC call -> returns CancellationError well before 5s timeout
        let startedAt = clock.now
        let inFlightTask = Task {
            try await client.connectAndPing()
        }
        try? await Task.sleep(for: .milliseconds(60))
        inFlightTask.cancel()

        var thrownInFlight: Error?
        do {
            _ = try await inFlightTask.value
        } catch {
            thrownInFlight = error
        }
        let elapsed = clock.now - startedAt
        #expect(thrownInFlight is CancellationError)
        #expect(elapsed < .seconds(1))

        // Case 2: Already-cancelled task fails immediately without dialing listener
        let acceptsBeforePreCancelled = delegate.acceptedConnectionCount.withLock { $0 }
        let preCancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.connectAndPing()
        }
        var thrownPreCancelled: Error?
        do {
            _ = try await preCancelledTask.value
        } catch {
            thrownPreCancelled = error
        }
        #expect(thrownPreCancelled is CancellationError)
        #expect(delegate.acceptedConnectionCount.withLock { $0 } == acceptsBeforePreCancelled)

        await client.disconnect()
        listener.invalidate()
    }

    @Test("ThermalPresetID English keys and legacy Chinese names resolve identically, and legacy silent falls back to systemAuto")
    func presetResolutionAndLegacySilentFallback() async throws {
        let backend = MultiFanBackend(fans: [
            FanReading(index: 0, currentRPM: 1400, minimumSafeRPM: 1000, maximumSafeRPM: 4900)
        ])
        let helper = RecordingHelperClient()
        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .seconds(60),
            heartbeatInterval: .seconds(60)
        )

        try await module.start()

        for presetKey in [
            ThermalPresetID.activeCooling,
            "积极散热",
            "  积极散热\n",
            ThermalPresetID.maxPerformance,
            "高负载开发"
        ] {
            try await module.setMode(.preset(presetKey))
            #expect(await module.currentSnapshot().mode == .preset(presetKey))
        }

        for legacySilent in [
            ThermalPresetID.legacySilentBalanced,
            "静音均衡",
            "  preset.silent_balanced\n"
        ] {
            try await module.setMode(.preset(ThermalPresetID.activeCooling))
            let restoresBefore = await helper.restoreCount
            try await module.setMode(.preset(legacySilent))
            #expect(await module.currentSnapshot().mode == .systemAuto)
            #expect(await helper.restoreCount == restoresBefore + 1)
        }

        await #expect(throws: FormaError.self) {
            try await module.setMode(.preset("preset.nonexistent"))
        }

        await module.stop()
    }

    @Test("FIX-010: default XPC callTimeout is 8s (survives 5.5s rollback window and times out near 8s)")
    func defaultXPCCallTimeoutIsEightSeconds() async throws {
        let delayedDelegate = DelayedOrHangingListenerDelegate(pingDelay: .milliseconds(5500))
        let delayedListener = NSXPCListener.anonymous()
        delayedListener.delegate = delayedDelegate
        delayedListener.resume()
        let delayedEndpoint = SendableListenerEndpoint(endpoint: delayedListener.endpoint)
        defer { delayedListener.invalidate() }

        let hangingDelegate = DelayedOrHangingListenerDelegate(pingDelay: nil)
        let hangingListener = NSXPCListener.anonymous()
        hangingListener.delegate = hangingDelegate
        hangingListener.resume()
        let hangingEndpoint = SendableListenerEndpoint(endpoint: hangingListener.endpoint)
        defer { hangingListener.invalidate() }

        let delayedClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: delayedEndpoint.endpoint) }
        )
        let hangingClient = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            makeConnection: { NSXPCConnection(listenerEndpoint: hangingEndpoint.endpoint) }
        )

        let clock = ContinuousClock()

        async let delayedReply: ThermalHelperPingReply = delayedClient.connectAndPing()
        async let timeoutObservation: (Error?, Duration) = {
            _ = try await hangingClient.connectAndPing()
            let startedAt = clock.now
            var caught: Error?
            do {
                _ = try await hangingClient.sendHeartbeat()
            } catch {
                caught = error
            }
            return (caught, clock.now - startedAt)
        }()

        let reply = try await delayedReply
        #expect(reply.isReachable == true)

        let (timeoutError, elapsed) = try await timeoutObservation
        if case let .helperConnectionFailed(reason)? = timeoutError as? FormaError {
            #expect(reason.contains("超时"))
        } else {
            Issue.record("Expected FormaError.helperConnectionFailed timeout, got \(String(describing: timeoutError))")
        }
        #expect(elapsed >= .milliseconds(7700))
        #expect(elapsed < .seconds(12))

        await delayedClient.disconnect()
        await hangingClient.disconnect()
    }

    @Test("FIX-010: invokeXPC intercepts cancellation right before calling proxy and never emits XPC message")
    func invokeXPCInterceptsCancellationBeforeProxyCall() async {
        let delegate = HangingListenerDelegate()
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        let endpointBox = SendableListenerEndpoint(endpoint: listener.endpoint)
        let proxy = RecordingHelperProxy()
        defer { listener.invalidate() }

        let client = ThermalHelperXPCClient(
            daemonAdapter: HelperDaemonServiceAdapter(queryStatus: { .enabled }, register: {}),
            callTimeout: .seconds(8),
            makeConnection: {
                let conn = CancelOnProxyLookupConnection(listenerEndpoint: endpointBox.endpoint)
                conn.recordingProxy = proxy
                return conn
            }
        )

        let probeTask = Task {
            try await client.connectAndPing()
        }

        var thrown: Error?
        do {
            _ = try await probeTask.value
        } catch {
            thrown = error
        }

        #expect(thrown is CancellationError)
        #expect(proxy.pingCallCount.withLock { $0 } == 0)
        await client.disconnect()
    }
}

private final class DelayedOrHangingHelperEndpoint: NSObject, FormaThermalHelperXPCProtocol, Sendable {
    private let pingDelay: Duration?

    init(pingDelay: Duration?) {
        self.pingDelay = pingDelay
    }

    func setFanTargetRPM(
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {}

    func restoreSystemAutoControl(
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {}

    func heartbeat(
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {}

    func pingStatus(
        withReply reply: @escaping @Sendable (Bool, Bool, Int, String) -> Void
    ) {
        guard let delay = pingDelay else {
            reply(true, false, 2, "1.0-test")
            return
        }
        Task {
            try? await Task.sleep(for: delay)
            reply(true, false, 2, "1.0-test")
        }
    }
}

private final class DelayedOrHangingListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private let endpoint: DelayedOrHangingHelperEndpoint

    init(pingDelay: Duration?) {
        self.endpoint = DelayedOrHangingHelperEndpoint(pingDelay: pingDelay)
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: FormaThermalHelperXPCProtocol.self)
        newConnection.exportedObject = endpoint
        newConnection.resume()
        return true
    }
}

private final class RecordingHelperProxy: NSObject, FormaThermalHelperXPCProtocol, Sendable {
    let pingCallCount = OSAllocatedUnfairLock<Int>(initialState: 0)

    func setFanTargetRPM(
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {}

    func restoreSystemAutoControl(
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {}

    func heartbeat(
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {}

    func pingStatus(
        withReply reply: @escaping @Sendable (Bool, Bool, Int, String) -> Void
    ) {
        pingCallCount.withLock { $0 += 1 }
        reply(true, false, 2, "1.0-test")
    }
}

private final class CancelOnProxyLookupConnection: NSXPCConnection {
    var recordingProxy: RecordingHelperProxy?

    override func remoteObjectProxyWithErrorHandler(
        _ handler: @escaping (any Error) -> Void
    ) -> Any {
        withUnsafeCurrentTask { $0?.cancel() }
        guard let recordingProxy else {
            return super.remoteObjectProxyWithErrorHandler(handler)
        }
        return recordingProxy
    }
}
