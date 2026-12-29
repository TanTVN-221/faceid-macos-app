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

/// Seconds spent in the background. Missing settings preserve the original session behavior.
enum AutoLock: Int, CaseIterable {
    case off = -1, immediately = 0, seconds30 = 30, minute = 60, minutes5 = 300, minutes15 = 900
}

enum Intent: Equatable {
    case open(String), changeProtection(Bool), disableLogin, quit, setFaceUnlock(Bool), manageFaces, openSettings
    case setAutoLock(String, AutoLock)
}

struct AccessRequest: Equatable {
    let id = UUID()
    let intent: Intent
}

/// Grants belong to live process instances and are discarded with the session.
struct AccessState {
    private var grants: [String: Set<pid_t>] = [:]
    private(set) var deadlines: [String: TimeInterval] = [:]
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

    func secondsUntilLock(_ app: String, now: TimeInterval) -> Int? {
        deadlines[app].map { Int(ceil(max(0, $0 - now))) }
    }

    /// An overdue return must reauthenticate even if the next timer tick hasn't fired yet.
    mutating func switched(to pid: pid_t, rules: [String: AutoLock], now: TimeInterval) -> Set<String> {
        var expired = expire(now: now)
        for (id, pids) in grants {
            guard let policy = rules[id], policy != .off, !pids.contains(pid) else {
                deadlines[id] = nil
                continue
            }
            if deadlines[id] == nil { deadlines[id] = now + TimeInterval(policy.rawValue) }
        }
        expired.formUnion(expire(now: now))
        return expired
    }

    mutating func expire(now: TimeInterval) -> Set<String> {
        let expired = Set(deadlines.compactMap { $0.value <= now ? $0.key : nil })
        for id in expired {
            deadlines[id] = nil
            grants[id] = nil
        }
        return expired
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
            deadlines[app] = nil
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
        deadlines[app] = nil
        waiting.removeAll { $0 == app }
        grants.removeValue(forKey: app)
        if pending?.intent == .open(app) { pending = nil }
        if launching?.intent == .open(app) { launching = nil }
    }

    mutating func revokeGrants() {
        deadlines.removeAll()
        grants.removeAll()
    }

    mutating func lockAll() {
        revokeGrants()
        waiting.removeAll()
        pending = nil
        launching = nil
    }
}
