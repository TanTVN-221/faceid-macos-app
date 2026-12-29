import Foundation

@main
struct AccessTests {
    static func main() {
        testAutoLock()
        let brave = "com.brave.Browser"
        let second = "example.second"
        var state = AccessState()
        precondition(!state.permits(brave, pid: 21))
        let first = state.begin(.open(brave))!
        precondition(state.begin(.open(brave)) == nil)
        state.lock(brave)
        let next = state.begin(.open(brave))!
        precondition(!state.finish(first, success: true, pids: [21]))
        precondition(state.finish(next, success: true, pids: [21]))
        precondition(state.permits(brave, pid: 21))
        precondition(!state.permits(second, pid: 21))
        precondition(!state.permits(brave, pid: 22))
        state.lock(brave)
        let failed = state.begin(.open(brave))!
        precondition(!state.finish(failed, success: false, pids: [21]))
        precondition(!state.permits(brave, pid: 21))
        let admin = state.begin(.changeProtection(false))!
        precondition(state.finish(admin, success: true, pids: [21]))
        precondition(!state.permits(brave, pid: 21))
        let quitting = state.begin(.quit)!
        state.lockAll()
        precondition(!state.finish(quitting, success: true, pids: []))
        let launch = state.begin(.open(brave))!
        precondition(state.finish(launch, success: true, pids: []))
        precondition(state.bindLaunch(launch, app: brave, pid: 33))
        precondition(!state.bindLaunch(launch, app: brave, pid: 34))
        precondition(state.permits(brave, pid: 33))
        let delayed: AccessRequest
        state.lockAll()
        delayed = state.begin(.open(brave))!
        precondition(state.finish(delayed, success: true, pids: []))
        state.lockAll()
        precondition(!state.bindLaunch(delayed, app: brave, pid: 35))
        let a = state.begin(.open(brave))!
        precondition(!state.enqueue(brave))
        precondition(state.enqueue(second) && !state.enqueue(second))
        precondition(state.enqueue("third") && state.nextOpen() == nil)
        state.lock("third")
        precondition(state.finish(a, success: true, pids: [42]))
        precondition(state.nextOpen() == second && state.nextOpen() == nil)
        let b = state.begin(.open(second))!
        precondition(state.finish(b, success: true, pids: [43]))
        state.lock(brave)
        precondition(!state.permits(brave, pid: 42) && state.permits(second, pid: 43))
        let start = state.begin(.open(brave))!
        precondition(state.finish(start, success: true, pids: []))
        precondition(state.enqueue("third") && state.nextOpen() == nil)
        state.lockAll()
        precondition(state.nextOpen() == nil && !state.permits(second, pid: 43))
        precondition(!state.bindLaunch(start, app: brave, pid: 42))
        let granted = state.begin(.open(brave))!
        precondition(state.finish(granted, success: true, pids: [44]))
        let editing = state.begin(.manageFaces)!
        precondition(state.enqueue(second) && state.enqueue("third"))
        precondition(state.finish(editing, success: true, pids: []))
        state.revokeGrants()
        precondition(!state.permits(brave, pid: 44))
        precondition(state.nextOpen() == second && state.nextOpen() == "third")
        print("PASS · policy changes revoke grants without losing queued requests")
        var hiding = HideTracker()
        hiding.update(visible: [21], now: 0)
        precondition(hiding.needsCover && hiding.failures.isEmpty)
        hiding.update(visible: [21, 22], now: 1.2)
        precondition(hiding.needsCover && hiding.failures == [21])
        hiding.update(visible: [21], now: 1.4)
        precondition(!hiding.needsCover && hiding.failures == [21])
        hiding.update(visible: [], now: 2)
        precondition(!hiding.needsCover && hiding.failures.isEmpty)
        hiding.update(visible: [21], now: 3)
        precondition(hiding.needsCover && hiding.failures.isEmpty)
        print("PASS · independent hide timeouts and recovery")
        print("PASS · independent grants, FIFO, deduplication and cancellation during launch")
        print("PASS · initial lock, duplicate prompts, stale replies, PID binding, fallback failure, admin isolation, relock and delayed launch")
    }

    private static func testAutoLock() {
        var state = AccessState()
        func grant(_ id: String, _ pid: pid_t) {
            let request = state.begin(.open(id))!
            precondition(state.finish(request, success: true, pids: [pid]))
        }
        grant("A", 10)
        grant("B", 11)
        grant("C", 12)
        grant("D", 13)
        let rules: [String: AutoLock] = ["A": .immediately, "B": .seconds30, "C": .minute]
        precondition(state.secondsUntilLock("B", now: 0) == nil)
        precondition(state.switched(to: 10, rules: rules, now: 0).isEmpty)
        precondition(state.secondsUntilLock("B", now: 0.25) == 30, "round a partial second up")
        precondition(state.secondsUntilLock("C", now: 1) == 59)
        precondition(state.secondsUntilLock("D", now: 1) == nil)
        precondition(state.switched(to: 99, rules: rules, now: 8) == ["A"])
        precondition(state.secondsUntilLock("A", now: 8) == nil)
        precondition(state.secondsUntilLock("B", now: 29.98) == 1)
        precondition(!state.permits("A", pid: 10))
        precondition(state.switched(to: 11, rules: rules, now: 29.99).isEmpty)
        precondition(state.secondsUntilLock("B", now: 29.99) == nil, "return cancels countdown")
        precondition(state.expire(now: 30).isEmpty && state.permits("B", pid: 11))
        precondition(state.switched(to: 99, rules: rules, now: 35).isEmpty)
        precondition(state.switched(to: 98, rules: rules, now: 55).isEmpty)
        precondition(state.secondsUntilLock("B", now: 55) == 10)
        precondition(state.secondsUntilLock("C", now: 60) == 0, "no negative countdown before expiry tick")
        let auth = state.begin(.open("E"))!
        precondition(state.expire(now: 60) == ["C"])
        precondition(!state.permits("C", pid: 12) && state.pending == auth)
        precondition(state.switched(to: 11, rules: rules, now: 65) == ["B"])
        precondition(!state.permits("B", pid: 11) && state.permits("D", pid: 13))
        precondition(state.finish(auth, success: false, pids: []) == false)
        grant("B", 14)
        precondition(state.switched(to: 99, rules: rules, now: 80).isEmpty)
        state.lock("B")
        precondition(state.secondsUntilLock("B", now: 81) == nil)
        grant("B", 15)
        precondition(state.expire(now: 120).isEmpty && state.permits("B", pid: 15))
        precondition(state.switched(to: 99, rules: rules, now: 130).isEmpty)
        state.lockAll()
        precondition(state.secondsUntilLock("B", now: 131) == nil)
        grant("B", 15)
        precondition(state.expire(now: 500).isEmpty && state.permits("B", pid: 15))
        print("PASS · live countdown, immediate and delayed locks, exact deadline, early return, independent timers and session reset")
    }
}
