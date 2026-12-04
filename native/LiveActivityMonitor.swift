import Foundation

struct LiveActivityEvent: Decodable, Sendable {
    let eventMessage: String
    let timestamp: String
    let processID: Int32
}

struct LiveActivities {
    static let start = "Create client element for Live Activity: "
    static let stop = ["Keeping departed live activity alive: ", "Releasing kept-alive live activity "]
    private(set) var events: [String: (date: Date, active: Bool)] = [:]
    private var agent: Int32?
    private var lastEvent = Date.distantPast
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return formatter
    }()

    mutating func read(_ event: LiveActivityEvent, runningAgent: Int32? = nil) {
        guard runningAgent == nil || runningAgent == event.processID,
              let date = formatter.date(from: event.timestamp) else { return }
        if agent != event.processID {
            guard date >= lastEvent else { return }
            agent = event.processID
            events.removeAll()
        }
        lastEvent = max(lastEvent, date)
        let active = event.eventMessage.hasPrefix(Self.start)
        guard let prefix = active ? Self.start : Self.stop.first(where: event.eventMessage.hasPrefix) else { return }
        let id = event.eventMessage.dropFirst(prefix.count)
            .drop(while: { $0 == " " || $0 == ":" }).prefix(while: \.isHexDigit).prefix(8).uppercased()
        guard id.count == 8, date >= events[id]?.date ?? .distantPast else { return }
        events[id] = (date, active)
    }

    mutating func hasActive(now: Date = Date()) -> Bool {
        events = events.filter { now.timeIntervalSince($0.value.date) < 8 * 60 * 60 }
        return events.values.contains { $0.active }
    }
}

@MainActor final class LiveActivityMonitor {
    nonisolated private static let predicate = #"process == "MenuBarAgent" AND category == "liveActivities" AND (eventMessage BEGINSWITH "Create client element for Live Activity: " OR eventMessage BEGINSWITH "Keeping departed live activity alive: " OR eventMessage BEGINSWITH "Releasing kept-alive live activity ")"#
    private var process: Process?
    private var tail = Data()
    private var activities = LiveActivities()
    private var started = false
    private(set) var loading = true
    var onChange: (() -> Void)?

    var active: Bool { activities.hasActive() }

    func start(agent: @escaping @MainActor () -> Int32?) {
        guard !started else { return }
        started = true
        openStream(agent: agent)
        Task { [weak self] in
            let events = await Task.detached(priority: .utility) {
                Self.replay()
            }.value
            guard let self, self.started else { return }
            for event in events { self.activities.read(event, runningAgent: agent()) }
            self.loading = false
            self.onChange?()
        }
    }

    private func openStream(agent: @escaping @MainActor () -> Int32?) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--style", "ndjson", "--predicate", Self.predicate]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.started else { return }
                if bytes.isEmpty {
                    self.process = nil
                    self.tail.removeAll()
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        guard let self, self.started, self.process == nil else { return }
                        self.openStream(agent: agent)
                    }
                } else {
                    self.ingest(bytes, agent: agent())
                }
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
    }

    func stop() {
        started = false
        if let pipe = process?.standardOutput as? Pipe {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }

    private func ingest(_ data: Data, agent: Int32?) {
        let wasActive = active
        tail.append(data)
        guard let end = tail.lastIndex(of: 10) else { return }
        let complete = tail.prefix(through: end)
        tail.removeFirst(complete.count)
        for event in Self.decode(complete) { activities.read(event, runningAgent: agent) }
        if wasActive != active { onChange?() }
    }

    nonisolated private static func replay() -> [LiveActivityEvent] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["show", "--last", "8h", "--style", "ndjson", "--predicate", predicate]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? decode(data) : []
    }

    nonisolated private static func decode(_ data: Data) -> [LiveActivityEvent] {
        let decoder = JSONDecoder()
        return data.split(separator: 10).compactMap { try? decoder.decode(LiveActivityEvent.self, from: Data($0)) }
    }
}
