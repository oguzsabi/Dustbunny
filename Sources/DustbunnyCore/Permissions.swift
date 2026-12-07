import Foundation
import SQLite3

/// One permission macOS gave (or refused) an app.
public struct PermissionGrant: Hashable, Sendable {
    public let service: String
    /// Bundle ID, or a path for command-line tools.
    public let client: String
    public let clientIsPath: Bool
    public let allowed: Bool
    public let lastChanged: Date?
}

/// Reads macOS's privacy permission database. Read-only; needs Full Disk Access to open.
public enum PermissionsReader {
    /// Service id → (name, System Settings anchor).
    public static let services: [String: (String, String)] = [
        "kTCCServiceCamera": ("Camera", "Privacy_Camera"),
        "kTCCServiceMicrophone": ("Microphone", "Privacy_Microphone"),
        "kTCCServiceScreenCapture": ("Screen & System Audio Recording", "Privacy_ScreenCapture"),
        "kTCCServiceAccessibility": ("Accessibility", "Privacy_Accessibility"),
        "kTCCServiceSystemPolicyAllFiles": ("Full Disk Access", "Privacy_AllFiles"),
        "kTCCServiceListenEvent": ("Input Monitoring", "Privacy_ListenEvent"),
        "kTCCServicePostEvent": ("Accessibility (control your Mac)", "Privacy_Accessibility"),
        "kTCCServiceAppleEvents": ("Automation", "Privacy_Automation"),
        "kTCCServiceSystemPolicyDesktopFolder": ("Desktop folder", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyDocumentsFolder": ("Documents folder", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyDownloadsFolder": ("Downloads folder", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyRemovableVolumes": ("Removable drives", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyNetworkVolumes": ("Network drives", "Privacy_FilesAndFolders"),
        "kTCCServicePhotos": ("Photos", "Privacy_Photos"),
        "kTCCServiceAddressBook": ("Contacts", "Privacy_Contacts"),
        "kTCCServiceCalendar": ("Calendars", "Privacy_Calendars"),
        "kTCCServiceReminders": ("Reminders", "Privacy_Reminders"),
        "kTCCServiceMediaLibrary": ("Media & Apple Music", "Privacy_Media"),
        "kTCCServiceBluetoothAlways": ("Bluetooth", "Privacy_Bluetooth"),
        "kTCCServiceDeveloperTool": ("Developer Tools", "Privacy_DevTools"),
        "kTCCServiceSystemPolicyAppData": ("App data", "Privacy_AppData"),
        "kTCCServiceSpeechRecognition": ("Speech Recognition", "Privacy_SpeechRecognition"),
    ]

    public static func databases(home: URL) -> [URL] {
        [home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
         URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")]
    }

    /// A read-only SQLite URI for `url`. The path is escaped, so a "?", "#" or "%" in it can't change what
    /// opens. Not `immutable`: that would skip the database's journal and show grants from before a change.
    static func uri(_ url: URL) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        return "file:\(url.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.path)?mode=ro"
    }

    /// Grants from the databases that could be opened. Unknown services are left out.
    public static func read(_ dbs: [URL]) -> [PermissionGrant] {
        var out = Set<PermissionGrant>()
        for url in dbs {
            // Read-only first, so recent changes in the journal show. If the journal can't be read without
            // writing (a read-only folder), fall back to reading the database file alone.
            var db: OpaquePointer?
            var stmt: OpaquePointer?
            for u in [uri(url), uri(url) + "&immutable=1"] {
                guard sqlite3_open_v2(u, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
                      sqlite3_prepare_v2(db, "SELECT service, client, client_type, auth_value, last_modified FROM access", -1, &stmt, nil) == SQLITE_OK
                else { sqlite3_close(db); db = nil; continue }
                break
            }
            guard db != nil, stmt != nil else { continue }
            defer { sqlite3_close(db) }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let s = sqlite3_column_text(stmt, 0), let c = sqlite3_column_text(stmt, 1) else { continue }
                let service = String(cString: s)
                guard services[service] != nil else { continue }
                let modified = sqlite3_column_int64(stmt, 4)
                out.insert(PermissionGrant(service: service, client: String(cString: c),
                                           clientIsPath: sqlite3_column_int(stmt, 2) == 1,
                                           allowed: sqlite3_column_int(stmt, 3) >= 2,
                                           lastChanged: modified > 0 ? Date(timeIntervalSince1970: TimeInterval(modified)) : nil))
            }
        }
        return out.sorted { ($0.service, $0.client) < ($1.service, $1.client) }
    }
}
