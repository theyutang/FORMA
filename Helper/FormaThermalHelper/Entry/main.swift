import Darwin
import Dispatch
import FormaThermal
import FormaThermalHelperCore
import Foundation
import os

private final class HelperDaemonBootstrap: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.forma.thermal-helper", category: "DaemonMain")
    private let sleepObserver = SystemPowerSleepObserver()
    private let xpcListener = NSXPCListener(machServiceName: ThermalHelperConstants.machServiceName)
    private let signalQueue = DispatchQueue(label: "com.forma.thermal-helper.signals", qos: .userInteractive)
    private var helperService: ThermalHelperService!
    private var sigtermSource: DispatchSourceSignal?
    private var sigintSource: DispatchSourceSignal?
    private var hasInitiatedShutdown = false

    init() {
        self.helperService = ThermalHelperService(
            onSelfUpgradeExitRequested: { [weak self] in
                self?.requestGracefulShutdown()
            }
        )
    }

    func run() -> Never {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        termSource.setEventHandler { [self] in
            gracefulShutdownAndExit()
        }
        termSource.resume()
        sigtermSource = termSource

        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        intSource.setEventHandler { [self] in
            gracefulShutdownAndExit()
        }
        intSource.resume()
        sigintSource = intSource

        _ = sleepObserver.start(
            onSystemWillSleep: { [helperService] in
                helperService?.handleSystemWillSleep()
            },
            onSystemDidWake: { [helperService] in
                helperService?.handleSystemDidWake()
            }
        )

        xpcListener.delegate = helperService
        xpcListener.resume()
        logger.info(
            "FormaThermalHelper v\(ThermalHelperConstants.helperVersion, privacy: .public) listening on \(ThermalHelperConstants.machServiceName, privacy: .public)"
        )

        dispatchMain()
    }

    private func requestGracefulShutdown() {
        signalQueue.async { [self] in
            gracefulShutdownAndExit()
        }
    }

    private func gracefulShutdownAndExit() -> Never {
        guard !hasInitiatedShutdown else {
            Darwin.exit(0)
        }
        hasInitiatedShutdown = true
        // Step 1: Cut off new XPC connections and stop sleep observer callbacks immediately
        xpcListener.invalidate()
        sleepObserver.stop()
        // Step 2: Synchronously drain helperService.transactionQueue, lock isTerminating=true, and restore F0Md=0
        helperService.handleDaemonTermination()
        Darwin.exit(0)
    }
}

HelperDaemonBootstrap().run()
