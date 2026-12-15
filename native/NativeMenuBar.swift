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

    func apply(hiding desired: Set<String>, showing: String? = nil, refresh: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { try self.updateSwitches(hiding: desired, showing: showing, refresh: refresh) })
            }
        }
    }

    func restoreOnQuit() throws {
        try queue.sync { try updateSwitches(hiding: []) }
    }

    private func updateSwitches(hiding desired: Set<String>, showing: String? = nil, refresh: Bool = false) throws {
        // The preferences daemon may briefly return stale data during a write.
        // Re-read and merge on each attempt instead of replaying an old domain.
        for delay in [0.0, 0.18, 0.45] {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            do {
                try reconcile(hiding: desired, showing: showing, refresh: refresh)
                return
            } catch where delay < 0.45 { continue }
        }
    }

    private func reconcile(hiding desired: Set<String>, showing: String?, refresh: Bool) throws {
        let previous = managed
        if previous.isEmpty && desired.isEmpty && showing == nil {
            applied = desired
            return
        }
        // An explicit Show can repair a switch disabled outside our journal.
        // Never reuse a cached success after a partial or unverified write.
        guard refresh || applied != desired || showing != nil || !previous.isSubset(of: desired) else { return }
        applied = nil
        // An allow-list assertion cannot undo a disabled macOS switch.
        var restoring = !previous.isSubset(of: desired)
        do {
            let exported = try defaults(["export", domain, "-"])
            guard var plist = try PropertyListSerialization.propertyList(from: exported, format: nil) as? [String: Any],
                  let data = plist["trackedApplications"] as? Data else {
                throw NativeMenuBarError.settingsUnavailable
            }
            let (updated, owned) = try Self.update(data, previous: previous, desired: desired, showing: showing)
            // Keep the original journal until the OS acknowledges the write, so a restart
            // can restore any switches that a partially completed update turned off.
            if updated != data || refresh {
                store(previous.union(owned))
                restoring = restoring || showing != nil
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
                      let actual = domain["trackedApplications"] as? Data,
                      try Self.matches(actual, previous: previous, desired: desired, showing: showing) else {
                    throw NativeMenuBarError.settingsUnavailable
                }
            }
            store(owned)
            applied = desired
        } catch {
            throw restoring ? NativeMenuBarError.restoreFailed : NativeMenuBarError.settingsUnavailable
        }
    }

    // macOS can reorder entries or update unrelated metadata while we verify.
    // A second merge must leave every requested switch unchanged.
    static func matches(_ actual: Data, previous: Set<String>, desired: Set<String>, showing: String?) throws -> Bool {
        let (merged, _) = try update(actual, previous: previous, desired: desired, showing: showing)
        return merged == actual
    }

    private func store(_ ids: Set<String>) {
        UserDefaults.standard.set(ids.sorted(), forKey: journalKey)
        UserDefaults.standard.synchronize()
    }

    static func update(_ data: Data, previous: Set<String>, desired: Set<String>, showing: String? = nil) throws -> (Data, Set<String>) {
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
            } else if previous.contains(bundle) || showing == bundle, !desired.contains(bundle), !allowed {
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
    case restoreFailed

    var errorDescription: String? {
        switch self {
        case .settingsUnavailable: "macOS menu bar settings are unavailable."
        case .restoreFailed: "Couldn’t restore macOS menu bar switches. Check Full Disk Access and retry."
        }
    }
}
