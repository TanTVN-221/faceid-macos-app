import Foundation

@main
struct AccessTests {
    static func main() {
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
        let admin = state.begin(.disable)!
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
        print("PASS · initial lock, duplicate prompts, stale replies, PID binding, fallback failure, admin isolation, relock and delayed launch")
    }
}
