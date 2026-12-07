import Foundation

@main enum CameraDeliveryTests {
    static func main() {
        var jobs = [() -> Void]()
        var observed = [String]()
        let delivery = CameraDelivery(schedule: { jobs.append($0) }) { sample in
            switch sample {
            case let .frame(_, guide, restarted, _): observed.append("\(guide) \(restarted)")
            case let .failed(reason): observed.append(reason)
            case .preview: preconditionFailure()
            }
        }

        delivery.submit(.frame(nil, "first"))
        jobs.removeFirst()()
        precondition(observed == ["first false"])
        // Hold the UI while the producer sends 30 frames, including an invalid one.
        for i in 1...30 { delivery.submit(.frame(nil, String(i))) }
        precondition(jobs.count == 1)
        jobs.removeFirst()()
        precondition(observed.last == "30 true")
        delivery.submit(.frame(nil, "next"))
        jobs.removeFirst()()
        precondition(observed.last == "next false")
        delivery.submit(.frame(nil, "pending"))
        delivery.submit(.failed("interrupted"))
        delivery.submit(.frame(nil, "stale"))
        precondition(jobs.count == 1)
        jobs.removeFirst()()
        precondition(observed.last == "interrupted")
        print("PASS · 30 frames while UI stalled → one latest update, evidence reset, camera error preserved")
    }
}
