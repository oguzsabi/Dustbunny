import Foundation
import DustbunnySensors

enum TemperatureReader {
    /// CPU die and battery temperatures in °C. Fields are nil where this Mac exposes no sensor.
    static func read() -> TemperatureSummary {
        let raw = DBReadTemperatures()
        var sensors: [String: Double] = [:]
        for (name, value) in raw { sensors[name] = value.doubleValue }
        return MonitorMath.summarizeTemperatures(sensors)
    }
}
