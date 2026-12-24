import Foundation
import DustbunnySensors

enum TemperatureReader {
    /// Processor, chip and battery temperatures in °C, and how hot macOS says the Mac is. Nil where there's no sensor.
    static func read() -> TemperatureSummary {
        let raw = DBReadTemperatures()
        var sensors: [String: Double] = [:]
        for (name, value) in raw { sensors[name] = value.doubleValue }
        return MonitorMath.summarizeTemperatures(sensors, cpu: DBReadCPUTemperature(),
                                                 heat: ProcessInfo.processInfo.thermalState)
    }
}
