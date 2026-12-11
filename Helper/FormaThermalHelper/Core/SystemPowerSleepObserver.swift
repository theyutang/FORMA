import Dispatch
import Foundation
import IOKit
import IOKit.pwr_mgt
import os

private final class PowerCallbackContext: @unchecked Sendable {
    var rootPort: io_connect_t = 0
    var notificationPort: IONotificationPortRef?
    var notifierObject: io_object_t = 0
    let onSystemWillSleep: @Sendable () -> Void
    let onSystemDidWake: @Sendable () -> Void

    init(
        onSystemWillSleep: @escaping @Sendable () -> Void,
        onSystemDidWake: @escaping @Sendable () -> Void
    ) {
        self.onSystemWillSleep = onSystemWillSleep
        self.onSystemDidWake = onSystemDidWake
    }
}

public final class SystemPowerSleepObserver: Sendable {
    private static let logger = Logger(subsystem: "com.forma.thermal-helper", category: "PowerSleep")
    private static let kIOMessageCanSystemSleepValue: UInt32 = 0xE000_0270
    private static let kIOMessageSystemWillSleepValue: UInt32 = 0xE000_0280
    private static let kIOMessageSystemWillNotSleepValue: UInt32 = 0xE000_0290
    private static let kIOMessageSystemHasPoweredOnValue: UInt32 = 0xE000_0300

    private let powerQueue = DispatchQueue(label: "com.forma.thermal-helper.power-sleep", qos: .userInteractive)
    private let contextLock = OSAllocatedUnfairLock<PowerCallbackContext?>(initialState: nil)

    public init() {}

    deinit {
        stop()
    }

    @discardableResult
    public func start(
        onSystemWillSleep: @escaping @Sendable () -> Void,
        onSystemDidWake: @escaping @Sendable () -> Void = {}
    ) -> Bool {
        stop()

        let context = PowerCallbackContext(
            onSystemWillSleep: onSystemWillSleep,
            onSystemDidWake: onSystemDidWake
        )
        let unmanaged = Unmanaged.passRetained(context)

        var notifyPort: IONotificationPortRef?
        var notifier: io_object_t = 0

        let callback: IOServiceInterestCallback = { refcon, _, messageType, messageArgument in
            guard let refcon else { return }
            let ctx = Unmanaged<PowerCallbackContext>.fromOpaque(refcon).takeUnretainedValue()
            let ackID = Int(bitPattern: messageArgument)

            switch messageType {
            case SystemPowerSleepObserver.kIOMessageCanSystemSleepValue:
                if ctx.rootPort != 0 {
                    IOAllowPowerChange(ctx.rootPort, ackID)
                }

            case SystemPowerSleepObserver.kIOMessageSystemWillSleepValue:
                // Synchronously lock sleep gate and restore AppleSMC auto fan control BEFORE acknowledging sleep!
                ctx.onSystemWillSleep()
                if ctx.rootPort != 0 {
                    IOAllowPowerChange(ctx.rootPort, ackID)
                }

            case SystemPowerSleepObserver.kIOMessageSystemWillNotSleepValue,
                 SystemPowerSleepObserver.kIOMessageSystemHasPoweredOnValue:
                // Reset Helper sleep gate when sleep is aborted or system finishes powering back on
                ctx.onSystemDidWake()

            default:
                break
            }
        }

        let rootPort = IORegisterForSystemPower(
            unmanaged.toOpaque(),
            &notifyPort,
            callback,
            &notifier
        )

        guard rootPort != 0, let notifyPort else {
            unmanaged.release()
            Self.logger.error("IORegisterForSystemPower failed to register sleep callback")
            return false
        }

        context.rootPort = rootPort
        context.notificationPort = notifyPort
        context.notifierObject = notifier
        IONotificationPortSetDispatchQueue(notifyPort, powerQueue)

        contextLock.withLock { $0 = context }
        Self.logger.info("Registered IORegisterForSystemPower sleep/wake watchdog observer")
        return true
    }

    public func stop() {
        let extracted = contextLock.withLock { current -> PowerCallbackContext? in
            let copy = current
            current = nil
            return copy
        }
        guard let extracted else { return }

        powerQueue.sync {
            if extracted.notifierObject != 0 {
                IODeregisterForSystemPower(&extracted.notifierObject)
                extracted.notifierObject = 0
            }
            if let port = extracted.notificationPort {
                IONotificationPortDestroy(port)
                extracted.notificationPort = nil
            }
            if extracted.rootPort != 0 {
                IOServiceClose(extracted.rootPort)
                extracted.rootPort = 0
            }
            Unmanaged.passUnretained(extracted).release()
        }
    }
}
