import Foundation
import DustbunnySensors
// Prints every temperature sensor this Mac exposes. Handy when adding support for a new chip.
for (name, value) in DBReadTemperatures().sorted(by: { $0.key < $1.key }) {
    print(String(format: "%-40@ %5.1f °C", name as NSString, value.doubleValue))
}
print(String(format: "%-40@ %5.1f °C", "Processor, hottest core (TCMb)" as NSString, DBReadCPUTemperature()))
