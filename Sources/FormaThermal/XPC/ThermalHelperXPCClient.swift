import FormaCore
import Foundation
import ServiceManagement
import os

public struct ThermalHelperPingReply: Sendable, Equatable {
    public let isReachable: Bool
    public let isManualOverrideActive: Bool
    public let fanCount: Int
    public let helperVersion: String

    public init(
        isReachable: Bool,
        isManualOverrideActive: Bool,
        fanCount: Int,
        helperVersion: String
    ) {
        self.isReachable = isReachable
        self.isManualOverrideActive = isManualOverrideActive
        self.fanCount = fanCount
        self.helperVersion = helperVersion
    }
}

public struct ThermalHelperHeartbeatReply: Sendable, Equatable {
    public let accepted: Bool
    public let isManualOverrideActive: Bool

    public init(accepted: Bool, isManualOverrideActive: Bool) {
        self.accepted = accepted
        self.isManualOverrideActive = isManualOverrideActive
    }
}

public enum HelperDaemonRegistrationState: Sendable, Equatable {
    case notRegistered
    case requiresApproval
    case enabled
    case notFound
}

public struct HelperDaemonServiceAdapter: Sendable {
    public var queryStatus: @Sendable () -> HelperDaemonRegistrationState
    public var register: @Sendable () throws -> Void
    public var unregister: @Sendable () async throws -> Void

    public init(
        queryStatus: @escaping @Sendable () -> HelperDaemonRegistrationState,
        register: @escaping @Sendable () throws -> Void,
        unregister: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.queryStatus = queryStatus
        self.register = register
        self.unregister = unregister
    }

    public static func live(plistName: String = ThermalHelperConstants.daemonPlistName) -> HelperDaemonServiceAdapter {
        HelperDaemonServiceAdapter(
            queryStatus: {
                let service = SMAppService.daemon(plistName: plistName)
                switch service.status {
                case .notRegistered:
                    return .notRegistered
                case .enabled:
                    return .enabled
                case .requiresApproval:
                    return .requiresApproval
                case .notFound:
                    return .notFound
                @unknown default:
                    return .notFound
                }
            },
            register: {
                let service = SMAppService.daemon(plistName: plistName)
                try service.register()
            },
            unregister: {
                let service = SMAppService.daemon(plistName: plistName)
                try await service.unregister()
            }
        )
    }

    public static let notInstalledStub = HelperDaemonServiceAdapter(
        queryStatus: { .notRegistered },
        register: {
            throw FormaError.helperConnectionFailed(reason: "当前构建未包含内嵌特权守护进程 plist")
        }
    )
}

public protocol ThermalHelperControlling: Sendable {
    func currentHelperStatus() async -> HelperStatus
    func registerDaemon() async throws -> HelperStatus
    func connectAndPing() async throws -> ThermalHelperPingReply
    func setFanTargetRPM(fanIndex: Int, targetRPM: Int) async throws -> Int
    func restoreSystemAutoControl() async throws
    func sendHeartbeat() async throws -> ThermalHelperHeartbeatReply
    func disconnect() async
    func setDisconnectHandler(_ handler: (@Sendable () -> Void)?) async
}

private final class OneShotContinuationGate<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var resumed = false
        var timeoutTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let continuation: CheckedContinuation<Result<Value, Error>, Never>

    init(continuation: CheckedContinuation<Result<Value, Error>, Never>) {
        self.continuation = continuation
    }

    func attachTimeoutTask(_ task: Task<Void, Never>) {
        let cancelImmediately = lock.withLock { state -> Bool in
            if state.resumed {
                return true
            }
            state.timeoutTask = task
            return false
        }
        if cancelImmediately {
            task.cancel()
        }
    }

    func resume(with result: Result<Value, Error>) {
        let taskToCancel = lock.withLock { state -> (Bool, Task<Void, Never>?) in
            guard !state.resumed else { return (false, nil) }
            state.resumed = true
            let existing = state.timeoutTask
            state.timeoutTask = nil
            return (true, existing)
        }
        if taskToCancel.0 {
            taskToCancel.1?.cancel()
            continuation.resume(returning: result)
        }
    }
}

private final class CancellationGateHolder<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var cancelled = false
        var gate: OneShotContinuationGate<Value>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    /// Returns `true` when task cancellation already fired before the gate attached.
    func attach(_ gate: OneShotContinuationGate<Value>) -> Bool {
        let cancelledAlready = lock.withLock { state -> Bool in
            if state.cancelled {
                return true
            }
            state.gate = gate
            return false
        }
        if cancelledAlready {
            gate.resume(with: .failure(CancellationError()))
            return true
        }
        return false
    }

    func cancel() {
        let gateToCancel = lock.withLock { state -> OneShotContinuationGate<Value>? in
            guard !state.cancelled else { return nil }
            state.cancelled = true
            let existing = state.gate
            state.gate = nil
            return existing
        }
        gateToCancel?.resume(with: .failure(CancellationError()))
    }

    func clear() {
        lock.withLock { state in
            state.gate = nil
        }
    }
}

private struct NonisolatedConnectionHolder: @unchecked Sendable {
    var connection: NSXPCConnection?
}

public actor ThermalHelperXPCClient: ThermalHelperControlling {
    private static let maxAutoProbeBackoffSeconds: TimeInterval = 16.0

    private let daemonAdapter: HelperDaemonServiceAdapter
    private let makeConnection: @Sendable () -> NSXPCConnection
    private let callTimeout: Duration
    private let autoProbeBackoffBaseSeconds: TimeInterval
    private let monotonicSeconds: @Sendable () -> TimeInterval

    /// Lock-protected reference mirror enabling synchronous `invalidate()` in `deinit` if released without `disconnect()`.
    private let connectionHolderLock = OSAllocatedUnfairLock(initialState: NonisolatedConnectionHolder())

    private var connection: NSXPCConnection?
    private var connectionGeneration: UInt64 = 0
    private var isVerifiedConnected = false
    private var consecutiveConnectFailures = 0
    private var nextAllowedAutoProbeUptime: TimeInterval = 0
    private var disconnectHandler: (@Sendable () -> Void)?

    public init(
        daemonAdapter: HelperDaemonServiceAdapter = .live(),
        callTimeout: Duration = .seconds(8),
        autoProbeBackoffBaseSeconds: TimeInterval = 0.5,
        monotonicSeconds: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        makeConnection: @escaping @Sendable () -> NSXPCConnection = {
            NSXPCConnection(
                machServiceName: ThermalHelperConstants.machServiceName,
                options: .privileged
            )
        }
    ) {
        self.daemonAdapter = daemonAdapter
        self.callTimeout = callTimeout
        self.autoProbeBackoffBaseSeconds = max(autoProbeBackoffBaseSeconds, 0.0)
        self.monotonicSeconds = monotonicSeconds
        self.makeConnection = makeConnection
    }

    deinit {
        let leakedConnection = connectionHolderLock.withLockUnchecked { holder -> NSXPCConnection? in
            let active = holder.connection
            holder.connection = nil
            return active
        }
        if let leakedConnection {
            leakedConnection.interruptionHandler = nil
            leakedConnection.invalidationHandler = nil
            leakedConnection.invalidate()
        }
    }

    public func setDisconnectHandler(_ handler: (@Sendable () -> Void)?) {
        disconnectHandler = handler
    }

    public func currentHelperStatus() async -> HelperStatus {
        if connection != nil && isVerifiedConnected {
            return .connected
        }

        switch daemonAdapter.queryStatus() {
        case .notRegistered, .notFound:
            resetBackoff()
            return .notInstalled
        case .requiresApproval:
            resetBackoff()
            return .requiresApproval
        case .enabled:
            // Respect exponential reconnect backoff during background status polling if daemon crashed or refused connection
            if monotonicSeconds() < nextAllowedAutoProbeUptime {
                return .registeredDisconnected
            }
            if (try? await connectAndPing()) != nil {
                return .connected
            }
            return .registeredDisconnected
        }
    }

    public func registerDaemon() async throws -> HelperStatus {
        resetBackoff()
        let preStatus = daemonAdapter.queryStatus()
        if preStatus == .enabled {
            if (try? await connectAndPing()) != nil {
                return .connected
            }
            return .registeredDisconnected
        }

        do {
            try daemonAdapter.register()
        } catch let nsError as NSError {
            let mapped = mapSMAppServiceError(nsError)
            switch mapped {
            case let .recoverableStatus(status):
                if status == .registeredDisconnected, (try? await connectAndPing()) != nil {
                    return .connected
                }
                return status
            case let .failure(formaError):
                throw formaError
            }
        }

        let postStatus = daemonAdapter.queryStatus()
        switch postStatus {
        case .enabled:
            if (try? await connectAndPing()) != nil {
                return .connected
            }
            return .registeredDisconnected
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .notInstalled
        }
    }

    @discardableResult
    public func connectAndPing() async throws -> ThermalHelperPingReply {
        let regState = daemonAdapter.queryStatus()
        switch regState {
        case .notRegistered, .notFound:
            throw FormaError.helperConnectionFailed(
                reason: "特权温控助手尚未安装注册（SMAppService 状态：未注册）"
            )
        case .requiresApproval:
            throw FormaError.permissionDenied(.privilegedHelper)
        case .enabled:
            break
        }

        // Attempt handshake; if the resident helper just performed a clean same-signer upgrade exit,
        // wait briefly for launchd to spawn the updated binary and retry once seamlessly.
        // Capture retry eligibility BEFORE attempt #1 because `interruptionHandler` increments
        // `consecutiveConnectFailures` asynchronously as the old Helper exits.
        let allowSingleUpgradeRetry = (consecutiveConnectFailures == 0)
        do {
            return try await performSingleHandshakeAttempt()
        } catch let firstError {
            if firstError is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            guard allowSingleUpgradeRetry,
                  daemonAdapter.queryStatus() == .enabled
            else {
                recordHandshakeFailureForBackoff()
                throw firstError
            }
            try await Task.sleep(for: .milliseconds(320))
            do {
                return try await performSingleHandshakeAttempt()
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw CancellationError()
                }
                recordHandshakeFailureForBackoff()
                throw error
            }
        }
    }

    private func performSingleHandshakeAttempt() async throws -> ThermalHelperPingReply {
        let conn = ensureConnection()
        let reply = try await invokeXPC(on: conn) { proxy, gate in
            proxy.pingStatus { isReachable, isManual, fanCount, version in
                gate.resume(
                    with: .success(
                        ThermalHelperPingReply(
                            isReachable: isReachable,
                            isManualOverrideActive: isManual,
                            fanCount: fanCount,
                            helperVersion: version
                        )
                    )
                )
            }
        }

        // Verify that `conn` is STILL the active actor connection after async suspension!
        guard connection === conn else {
            throw FormaError.helperConnectionFailed(reason: "握手期间特权温控助手 XPC 连接已断开或被更替")
        }

        guard reply.isReachable else {
            teardownConnectionIfMatching(conn, notifyDisconnect: false)
            throw FormaError.helperConnectionFailed(reason: "特权温控助手握手返回不可用状态")
        }

        resetBackoff()
        isVerifiedConnected = true
        return reply
    }

    public func setFanTargetRPM(fanIndex: Int, targetRPM: Int) async throws -> Int {
        if connection == nil || !isVerifiedConnected {
            _ = try await connectAndPing()
        }
        guard let conn = connection, isVerifiedConnected else {
            throw FormaError.helperConnectionFailed(reason: "特权温控助手 XPC 连接未就绪")
        }

        return try await invokeXPC(on: conn) { proxy, gate in
            proxy.setFanTargetRPM(fanIndex: fanIndex, targetRPM: targetRPM) { succeeded, clampedRPM, errorText in
                if succeeded {
                    gate.resume(with: .success(clampedRPM))
                } else {
                    gate.resume(
                        with: .failure(
                            FormaError.hardwareIOFailed(
                                component: "FormaThermalHelper",
                                code: -1,
                                message: errorText ?? "SMC 风扇转速写入被特权助手拒绝"
                            )
                        )
                    )
                }
            }
        }
    }

    public func restoreSystemAutoControl() async throws {
        guard let conn = connection else {
            // If daemon is enabled, briefly connect to ensure hardware auto mode is restored
            if daemonAdapter.queryStatus() == .enabled, (try? await connectAndPing()) != nil, let fresh = connection {
                try await performRestore(on: fresh)
            }
            return
        }
        try await performRestore(on: conn)
    }

    public func sendHeartbeat() async throws -> ThermalHelperHeartbeatReply {
        guard let conn = connection, isVerifiedConnected else {
            throw FormaError.helperConnectionFailed(reason: "特权温控助手未连接，无法发送看门狗心跳")
        }

        return try await invokeXPC(on: conn) { proxy, gate in
            proxy.heartbeat { accepted, isManual, errorText in
                if accepted {
                    gate.resume(
                        with: .success(
                            ThermalHelperHeartbeatReply(
                                accepted: true,
                                isManualOverrideActive: isManual
                            )
                        )
                    )
                } else {
                    gate.resume(
                        with: .failure(
                            FormaError.helperConnectionFailed(
                                reason: errorText ?? "特权温控助手拒绝心跳或已触发安全回退"
                            )
                        )
                    )
                }
            }
        }
    }

    public func disconnect() {
        teardownCurrentConnection(notifyDisconnect: false)
    }

    // MARK: - Internal XPC Plumbing & Reconnect Backoff

    private func resetBackoff() {
        consecutiveConnectFailures = 0
        nextAllowedAutoProbeUptime = 0
    }

    private func recordHandshakeFailureForBackoff() {
        guard autoProbeBackoffBaseSeconds > 0 else { return }
        consecutiveConnectFailures = min(consecutiveConnectFailures + 1, 10)
        let multiplier = pow(2.0, Double(consecutiveConnectFailures - 1))
        let delay = min(autoProbeBackoffBaseSeconds * multiplier, Self.maxAutoProbeBackoffSeconds)
        nextAllowedAutoProbeUptime = monotonicSeconds() + delay
    }

    private func performRestore(on conn: NSXPCConnection) async throws {
        let _: Bool = try await invokeXPC(on: conn) { proxy, gate in
            proxy.restoreSystemAutoControl { succeeded, errorText in
                if succeeded {
                    gate.resume(with: .success(true))
                } else {
                    gate.resume(
                        with: .failure(
                            FormaError.hardwareIOFailed(
                                component: "FormaThermalHelper",
                                code: -2,
                                message: errorText ?? "恢复系统自动温控失败"
                            )
                        )
                    )
                }
            }
        }
    }

    private func ensureConnection() -> NSXPCConnection {
        if let existing = connection {
            return existing
        }

        connectionGeneration &+= 1
        let expectedGen = connectionGeneration
        let created = makeConnection()
        created.remoteObjectInterface = NSXPCInterface(with: FormaThermalHelperXPCProtocol.self)

        created.interruptionHandler = { [weak self] in
            Task {
                await self?.handleRemoteDisconnect(generation: expectedGen, invalidated: false)
            }
        }
        created.invalidationHandler = { [weak self] in
            Task {
                await self?.handleRemoteDisconnect(generation: expectedGen, invalidated: true)
            }
        }

        connection = created
        connectionHolderLock.withLockUnchecked { $0.connection = created }
        created.resume()
        return created
    }

    private func invokeXPC<Value: Sendable>(
        on conn: NSXPCConnection,
        call: @Sendable (any FormaThermalHelperXPCProtocol, OneShotContinuationGate<Value>) -> Void
    ) async throws -> Value {
        try Task.checkCancellation()

        let timeout = callTimeout
        let cancellationHolder = CancellationGateHolder<Value>()
        defer { cancellationHolder.clear() }

        let result: Result<Value, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let gate = OneShotContinuationGate<Value>(continuation: continuation)
                if cancellationHolder.attach(gate) {
                    return
                }

                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: timeout)
                        gate.resume(
                            with: .failure(
                                FormaError.helperConnectionFailed(reason: "特权温控助手 XPC 响应超时")
                            )
                        )
                    } catch {}
                }
                gate.attachTimeoutTask(timeoutTask)

                let rawProxy = conn.remoteObjectProxyWithErrorHandler { error in
                    gate.resume(
                        with: .failure(
                            FormaError.helperConnectionFailed(
                                reason: "XPC 通信中断：\(error.localizedDescription)"
                            )
                        )
                    )
                }

                guard let typedProxy = rawProxy as? any FormaThermalHelperXPCProtocol else {
                    gate.resume(
                        with: .failure(
                            FormaError.helperConnectionFailed(reason: "无法获取 FormaThermalHelperXPCProtocol 代理对象")
                        )
                    )
                    return
                }

                if Task.isCancelled {
                    gate.resume(with: .failure(CancellationError()))
                    return
                }

                call(typedProxy, gate)
            }
        } onCancel: {
            cancellationHolder.cancel()
        }

        switch result {
        case let .success(value):
            return value
        case let .failure(error):
            if case .helperConnectionFailed = error as? FormaError {
                // Only tear down if `self.connection` is STILL the exact failing `conn`!
                teardownConnectionIfMatching(conn, notifyDisconnect: false)
            }
            throw error
        }
    }

    private func handleRemoteDisconnect(generation: UInt64, invalidated: Bool) {
        guard connectionGeneration == generation else { return }
        let wasVerified = isVerifiedConnected
        isVerifiedConnected = false
        recordHandshakeFailureForBackoff()

        if invalidated {
            connection?.interruptionHandler = nil
            connection?.invalidationHandler = nil
            connection = nil
            connectionHolderLock.withLockUnchecked { $0.connection = nil }
        } else {
            teardownCurrentConnection(notifyDisconnect: false)
        }

        FormaLogger.thermal.warning(
            "FormaThermalHelper XPC connection \(invalidated ? "invalidated" : "interrupted", privacy: .public)"
        )

        if wasVerified, let callback = disconnectHandler {
            callback()
        }
    }

    private func teardownConnectionIfMatching(_ target: NSXPCConnection, notifyDisconnect: Bool) {
        guard connection === target else {
            return
        }
        teardownCurrentConnection(notifyDisconnect: notifyDisconnect)
    }

    private func teardownCurrentConnection(notifyDisconnect: Bool) {
        connectionGeneration &+= 1
        let wasVerified = isVerifiedConnected
        isVerifiedConnected = false

        if let existing = connection {
            existing.interruptionHandler = nil
            existing.invalidationHandler = nil
            connection = nil
            connectionHolderLock.withLockUnchecked { $0.connection = nil }
            existing.invalidate()
        }

        if notifyDisconnect, wasVerified, let callback = disconnectHandler {
            callback()
        }
    }

    private enum MappedSMError {
        case recoverableStatus(HelperStatus)
        case failure(FormaError)
    }

    private func mapSMAppServiceError(_ nsError: NSError) -> MappedSMError {
        if nsError.domain == SMAppServiceErrorDomain {
            switch nsError.code {
            case kSMErrorAlreadyRegistered:
                let current = daemonAdapter.queryStatus()
                return .recoverableStatus(current == .requiresApproval ? .requiresApproval : .registeredDisconnected)
            case kSMErrorLaunchDeniedByUser:
                return .recoverableStatus(.requiresApproval)
            case kSMErrorInvalidSignature:
                return .failure(
                    .helperConnectionFailed(
                        reason: "系统拒绝守护进程签名（kSMErrorInvalidSignature）：SMAppService.daemon 需使用含 Apple Team ID 的开发者证书签名并将 FORMA.app 置于 /Applications"
                    )
                )
            default:
                break
            }
        }
        return .failure(
            .helperConnectionFailed(
                reason: "注册特权温控守护进程失败（code=\(nsError.code)）：\(nsError.localizedDescription)"
            )
        )
    }
}
