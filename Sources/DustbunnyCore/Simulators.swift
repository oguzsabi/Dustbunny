import Foundation

/// Simulators `simctl` reports as unavailable. Read from `xcrun simctl list devices unavailable -j`,
/// so the confirm can name each one and only those get removed.
public enum Simulators {
    public struct Device: Equatable, Sendable {
        public let udid: String
        public let name: String
        public let reason: String
    }

    private struct List: Decodable {
        struct Entry: Decodable {
            let udid: String
            let name: String
            let isAvailable: Bool?
            let availabilityError: String?
        }
        let devices: [String: [Entry]]
    }

    /// Unavailable devices in `simctl list devices unavailable -j` output. Anything that isn't a plain
    /// UDID is dropped, so only real device IDs ever reach `simctl delete`.
    public static func unavailable(fromJSON data: Data) -> [Device] {
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { return [] }
        return list.devices.keys.sorted().flatMap { runtime in
            (list.devices[runtime] ?? []).compactMap { e -> Device? in
                guard e.isAvailable != true, UUID(uuidString: e.udid) != nil else { return nil }
                return Device(udid: e.udid, name: e.name, reason: e.availabilityError ?? "")
            }
        }
    }
}
