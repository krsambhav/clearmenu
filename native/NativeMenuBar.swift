import Foundation

/// Edits only the per-app switch data in macOS's menu bar preferences.
final class NativeMenuBar: @unchecked Sendable {
    // All access to the switch journal and applied state runs on this queue.
    private let queue = DispatchQueue(label: "ClearMenu.NativeMenuBar")
    private let journalKey = "native-menu-bar-managed-v1"
    private let domain = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter").path

    private var managed: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: journalKey) ?? [])
    }

    private var applied: Set<String>?

    func apply(hiding desired: Set<String>) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { try self.updateSwitches(hiding: desired) })
            }
        }
    }

    func restoreOnQuit() throws {
        try queue.sync { try updateSwitches(hiding: []) }
    }

    private func updateSwitches(hiding desired: Set<String>) throws {
        let previous = managed
        if previous.isEmpty && desired.isEmpty {
            applied = desired
            return
        }
        guard applied != desired else { return }
        let exported = try defaults(["export", domain, "-"])
        guard var plist = try PropertyListSerialization.propertyList(from: exported, format: nil) as? [String: Any],
              let data = plist["trackedApplications"] as? Data else {
            throw NativeMenuBarError.settingsUnavailable
        }
        let (updated, owned) = try Self.update(data, previous: previous, desired: desired)
        // Keep the original journal until the OS acknowledges the write, so a restart
        // can restore any switches that a partially completed update turned off.
        if updated != data || !owned.isEmpty {
            store(previous.union(owned))
            plist["trackedApplications"] = updated
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("ClearMenu-switches-\(UUID().uuidString).plist")
            defer { try? FileManager.default.removeItem(at: file) }
            let payload = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            try payload.write(to: file, options: .atomic)
            // Import republishes the preference domain to MenuBarAgent. A
            // single-key write can persist while the running bar stays stale.
            _ = try defaults(["import", domain, file.path])
            let verified = try defaults(["export", domain, "-"])
            guard let domain = try PropertyListSerialization.propertyList(from: verified, format: nil) as? [String: Any],
                  domain["trackedApplications"] as? Data == updated else {
                throw NativeMenuBarError.settingsUnavailable
            }
        }
        store(owned)
        applied = desired
    }

    private func store(_ ids: Set<String>) {
        UserDefaults.standard.set(ids.sorted(), forKey: journalKey)
        UserDefaults.standard.synchronize()
    }

    static func update(_ data: Data, previous: Set<String>, desired: Set<String>) throws -> (Data, Set<String>) {
        guard var rows = try PropertyListSerialization.propertyList(from: data, format: nil) as? [Any],
              rows.count.isMultiple(of: 2) else { throw NativeMenuBarError.settingsUnavailable }
        var owned = previous.intersection(desired)
        var undiscovered = desired
        var changed = false
        for index in stride(from: 0, to: rows.count, by: 2) {
            guard let key = rows[index] as? [String: Any],
                  let bundle = (key["bundle"] as? [String: Any])?["_0"] as? String,
                  var settings = rows[index + 1] as? [String: Any] else { continue }
            undiscovered.remove(bundle)
            let allowed = settings["isAllowed"] as? Bool ?? true
            if desired.contains(bundle), allowed {
                settings["isAllowed"] = false
                owned.insert(bundle)
            } else if previous.contains(bundle), !desired.contains(bundle), !allowed {
                settings["isAllowed"] = true
            } else {
                continue
            }
            rows[index + 1] = settings
            changed = true
        }
        for bundle in undiscovered.sorted() {
            let key = ["bundle": ["_0": bundle]]
            rows.append(key)
            rows.append(["isAllowed": false, "location": key, "menuItemLocations": [key]] as [String: Any])
            owned.insert(bundle)
            changed = true
        }
        let updated = changed ? try PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0) : data
        return (updated, owned)
    }

    private func defaults(_ arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NativeMenuBarError.settingsUnavailable }
        return data
    }
}

enum NativeMenuBarError: LocalizedError {
    case settingsUnavailable

    var errorDescription: String? { "macOS menu bar settings are unavailable." }
}
