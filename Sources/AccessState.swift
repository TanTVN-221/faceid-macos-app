import Foundation

/// One unresponsive app must not keep the screen covered or consume the next app's timeout.
struct HideTracker {
    private var started = [pid_t: TimeInterval]()
    private(set) var failures = Set<pid_t>()
    var needsCover: Bool { started.count > failures.count }

    mutating func update(visible: Set<pid_t>, now: TimeInterval) {
        started = started.filter { visible.contains($0.key) }
        for pid in visible where started[pid] == nil { started[pid] = now }
        failures = Set(started.compactMap { now - $0.value >= 1 ? $0.key : nil })
    }
}

enum Intent: Equatable {
    case open(String), changeProtection(Bool), disableLogin, quit, setFaceUnlock(Bool), manageFaces, openSettings
}

struct AccessRequest: Equatable {
    let id = UUID()
    let intent: Intent
}

/// Grants belong to live process instances and are discarded with the session.
struct AccessState {
    private var grants: [String: Set<pid_t>] = [:]
    private(set) var pending: AccessRequest?
    private(set) var launching: AccessRequest?
    private var waiting = [String]()

    mutating func enqueue(_ app: String) -> Bool {
        guard pending?.intent != .open(app), launching?.intent != .open(app),
              !waiting.contains(app) else { return false }
        waiting.append(app)
        return true
    }

    mutating func nextOpen() -> String? {
        guard pending == nil, launching == nil, !waiting.isEmpty else { return nil }
        return waiting.removeFirst()
    }

    func permits(_ app: String, pid: pid_t) -> Bool {
        grants[app]?.contains(pid) == true
    }

    mutating func begin(_ intent: Intent) -> AccessRequest? {
        guard pending == nil, launching == nil else { return nil }
        let request = AccessRequest(intent: intent)
        pending = request
        return request
    }

    mutating func finish(_ request: AccessRequest, success: Bool, pids: Set<pid_t>) -> Bool {
        guard pending == request else { return false }
        pending = nil
        guard success else { return false }
        if case let .open(app) = request.intent {
            grants[app] = pids
            if pids.isEmpty { launching = request }
        }
        return true
    }

    mutating func bindLaunch(_ request: AccessRequest, app: String, pid: pid_t) -> Bool {
        guard launching == request, request.intent == .open(app) else { return false }
        launching = nil
        grants[app] = [pid]
        return true
    }

    mutating func lock(_ app: String) {
        waiting.removeAll { $0 == app }
        grants.removeValue(forKey: app)
        if pending?.intent == .open(app) { pending = nil }
        if launching?.intent == .open(app) { launching = nil }
    }

    mutating func lockAll() {
        waiting.removeAll()
        grants.removeAll()
        pending = nil
        launching = nil
    }
}
