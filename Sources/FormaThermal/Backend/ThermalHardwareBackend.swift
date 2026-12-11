import Dispatch
import FormaCore
import Foundation

public struct RawThermalHardwareSample: Sendable, Equatable {
    public let smcConnected: Bool
    public let fanCount: Int?
    public let fans: [FanReading]
    public let sensors: [ThermalSensorReading]
    public let iohidSensorCount: Int
    public let thermalPressure: SystemThermalPressure
    public let timestamp: Date

    public init(
        smcConnected: Bool,
        fanCount: Int?,
        fans: [FanReading],
        sensors: [ThermalSensorReading],
        iohidSensorCount: Int,
        thermalPressure: SystemThermalPressure,
        timestamp: Date = Date()
    ) {
        self.smcConnected = smcConnected
        self.fanCount = fanCount
        self.fans = fans
        self.sensors = sensors
        self.iohidSensorCount = iohidSensorCount
        self.thermalPressure = thermalPressure
        self.timestamp = timestamp
    }
}

public protocol ThermalHardwareBackend: Sendable {
    func readFanCount() -> Int?
    func sampleRawState() -> RawThermalHardwareSample
    func sampleRawStateAsync() async -> RawThermalHardwareSample
    func close()
}

public extension ThermalHardwareBackend {
    func sampleRawStateAsync() async -> RawThermalHardwareSample {
        sampleRawState()
    }
}

public final class LiveThermalHardwareBackend: ThermalHardwareBackend, Sendable {
    private let smcClient: AppleSMCReadClient
    private let hidReader: IOHIDTemperatureReader
    private let samplingQueue = DispatchQueue(label: "com.forma.thermal.hardware-pipeline", qos: .utility)
    private let readProcessThermalPressure: @Sendable () -> SystemThermalPressure
    private let now: @Sendable () -> Date

    public init(
        smcClient: AppleSMCReadClient = AppleSMCReadClient(),
        hidReader: IOHIDTemperatureReader = IOHIDTemperatureReader(),
        readProcessThermalPressure: @escaping @Sendable () -> SystemThermalPressure = {
            SystemThermalPressure(processThermalState: ProcessInfo.processInfo.thermalState)
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.smcClient = smcClient
        self.hidReader = hidReader
        self.readProcessThermalPressure = readProcessThermalPressure
        self.now = now
    }

    deinit {
        close()
    }

    public func readFanCount() -> Int? {
        smcClient.readFanCount()
    }

    public func sampleRawState() -> RawThermalHardwareSample {
        let smcSnap = smcClient.readSnapshot()
        let smcHasTemperatures = smcSnap.isConnected && !smcSnap.temperatureValuesByKey.isEmpty
        // Pre-filter IOHID to storageOnly (NAND/SSD) when SMC is online, eliminating 37 redundant CopyEvent IPCs!
        let hidSnap = hidReader.readSnapshot(storageOnly: smcHasTemperatures)
        let unifiedSensors = ThermalSensorCatalog.buildUnifiedReadings(
            smcTemperatures: smcSnap.temperatureValuesByKey,
            hidTemperatures: hidSnap.temperatures
        )
        let pressure = readProcessThermalPressure()

        return RawThermalHardwareSample(
            smcConnected: smcSnap.isConnected,
            fanCount: smcSnap.fanCount,
            fans: smcSnap.fans,
            sensors: unifiedSensors,
            iohidSensorCount: hidSnap.totalSensorCount,
            thermalPressure: pressure,
            timestamp: now()
        )
    }

    public func sampleRawStateAsync() async -> RawThermalHardwareSample {
        await withCheckedContinuation { continuation in
            samplingQueue.async {
                let sample = self.sampleRawState()
                continuation.resume(returning: sample)
            }
        }
    }

    public func close() {
        smcClient.close()
        hidReader.close()
    }
}
