import Foundation

enum Intent: Equatable {
    case open(String), disable, disableLogin, quit, setFaceUnlock(Bool), manageFaces, openSettings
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
        grants.removeValue(forKey: app)
        if pending?.intent == .open(app) { pending = nil }
        if launching?.intent == .open(app) { launching = nil }
    }

    mutating func lockAll() {
        grants.removeAll()
        pending = nil
        launching = nil
    }
}
