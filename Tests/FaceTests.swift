import Foundation

@main enum FaceTests {
    static func main() {
        let suite = "local.javis.pin-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstPIN = PINAttempts(defaults: defaults, id: "first")
        let secondPIN = PINAttempts(defaults: defaults, id: "second")
        precondition(firstPIN.fail(now: 100) == 2)
        precondition(secondPIN.remaining(now: 101) == 0)
        precondition(secondPIN.fail(now: 101) == 2)
        secondPIN.clear()
        precondition(firstPIN.remaining(now: 101) == 1)
        precondition(firstPIN.delay(now: 101.75) == 0.25 && firstPIN.remaining(now: 101.75) == 1)
        precondition(firstPIN.delay(now: 102) == 0)
        precondition(PINAttempts(defaults: defaults, id: "first").fail(now: 102) == 4)
        firstPIN.clear()
        precondition(firstPIN.remaining(now: 103) == 0 && firstPIN.fail(now: 104) == 2)
        print("PASS · independent persistent PIN throttling and reset")

        // Different spatial textures with exactly the same overall intensity distribution.
        let side = FacePrint.side
        let vertical = (0..<side*side).map { UInt8(($0 % side) % 8 < 4 ? 40 : 180) }
        let horizontal = (0..<side*side).map { UInt8(($0 / side) % 8 < 4 ? 40 : 180) }
        let a = FacePrint(pixels: vertical)!
        let b = FacePrint(pixels: horizontal)!
        let brighter = FacePrint(pixels: vertical.map { $0 + 15 })!
        precondition(a.distance(to: a) == 0 && a.distance(to: brighter) == 0)
        precondition(a.distance(to: b) > FacePrint.threshold)
        precondition(FacePrint(pixels: [0]) == nil)
        precondition(FacePrint(pixels: Array(repeating: 128, count: side*side)) == nil)
        let profile = FaceProfile(samples: [a, a, a])!
        precondition(profile.matches([brighter, a, a]))
        precondition(!profile.matches([b, b, a]))
        precondition(!profile.matches([]))
        var scoped = profile
        precondition(scoped.allows("A"))
        scoped.setAccess(["A"])
        let restored = try! JSONDecoder().decode(FaceProfile.self, from: JSONEncoder().encode(scoped))
        precondition(restored.isValid && restored.allows("A") && !restored.allows("B"))
        scoped.setAccess([])
        precondition(scoped.isValid && !scoped.allows("A"))
        scoped.setAccess(nil)
        precondition(scoped.isValid && scoped.allows("B"))
        print("PASS · legacy, selected apps, no apps and unrestricted access")
        let other = FaceProfile(samples: [b,b,b])!
        var run = FaceMatchRun(profiles: [other, profile])
        for _ in 0..<11 { precondition(run.observe(a) == nil) }
        precondition(run.observe(nil) == nil && run.count == 0)
        for _ in 0..<11 { precondition(run.observe(a) == nil) }
        precondition(run.observe(a) == true)
        var moving = FaceMatchRun(profiles: [profile])
        for _ in 0..<5 { precondition(moving.observe(a) == nil) }
        precondition(moving.observe(b) == nil)
        for _ in 1..<FaceMatchRun.requiredFrames {
            precondition(moving.observe(a) == nil, "a transient mismatch during movement must allow recovery")
        }
        precondition(moving.observe(a) == true, "require a new full streak after movement")
        var mixed = FaceMatchRun(profiles: [profile, other])
        for frame in 0..<11 { precondition(mixed.observe(frame < 6 ? a : b) == nil) }
        precondition(mixed.observe(b) == nil && mixed.count == 6)
        for _ in 0..<5 { precondition(mixed.observe(b) == nil) }
        precondition(mixed.observe(b) == true)
        var unknown = FaceMatchRun(profiles: [profile])
        for _ in 0..<11 { precondition(unknown.observe(b) == nil) }
        precondition(unknown.observe(b) == false)
        var empty = FaceMatchRun(profiles: [])
        precondition(empty.observe(a) == false)
        for (fps, expectedLast) in [(15, 11), (30, 11), (60, 22)] {
            var clock = FramePacer(purpose: .unlock)
            let indices = (0...expectedLast).filter { clock.accept(Double($0) / Double(fps)) }
            precondition(indices.count == 12 && indices.last == expectedLast)
        }
        var clock = FramePacer(purpose: .unlock)
        precondition(clock.accept(1) && !clock.accept(1) && !clock.accept(0.9))
        precondition(!clock.accept(.nan) && !clock.accept(.infinity) && clock.accept(1.04))
        var enrollment = FramePacer(purpose: .manual)
        precondition((0..<56).filter { enrollment.accept(Double($0)/30) }.count == 12)
        var enrollmentRun = AngleEnrollment()
        let center = FaceAngles(yaw: 0, pitch: 0)
        let oneSide = FaceAngles(yaw: 20, pitch: 0)
        let opposite = FaceAngles(yaw: -20, pitch: 0)
        let down = FaceAngles(yaw: 0, pitch: 15)
        let up = FaceAngles(yaw: 0, pitch: -15)
        // A borderline texture can match at unlock yet must never become a template.
        var changed = vertical
        changed.replaceSubrange(0..<(18 * side), with: horizontal.prefix(18 * side))
        let borderline = FacePrint(pixels: changed)!
        precondition(a.matches(borderline) && !a.matchesForEnrollment(borderline))
        var anchored = AngleEnrollment(existingReference: a)
        for _ in 0..<4 { anchored.observe(borderline, center) }
        precondition(anchored.profile == nil)
        for _ in 0..<4 { anchored.observe(a, center) }
        for _ in 0..<4 { anchored.observe(borderline, oneSide) }
        precondition(anchored.count == 1)
        anchored.interrupt()
        for _ in 0..<4 { anchored.observe(borderline, center) }
        for _ in 0..<4 { anchored.observe(a, oneSide) }
        precondition(anchored.count == 1, "resuming also requires the stricter identity check")
        // The same texture must not admit two different SFace identities.
        var first = a, second = a, turned = b
        var vector = [Float](repeating: 0, count: 128)
        vector[0] = 1
        first.enrollmentEmbedding = vector
        turned.enrollmentEmbedding = vector
        vector.swapAt(0, 1)
        second.enrollmentEmbedding = vector
        precondition(first.matchesForEnrollment(turned) && !first.matchesForEnrollment(second))
        precondition(!first.matchesForEnrollment(a), "missing embedding must fail closed")
        var invalid = first
        invalid.enrollmentEmbedding = [Float](repeating: .nan, count: 128)
        precondition(!invalid.isValid && !first.matchesForEnrollment(invalid))
        var migrating = AngleEnrollment(existingReference: a)
        for frame in [first, second, first, second] { migrating.observe(frame, center) }
        precondition(migrating.count == 0, "legacy migration requires one live frontal identity")
        for _ in 0..<4 { migrating.observe(first, center) }
        for _ in 0..<4 { migrating.observe(second, oneSide) }
        precondition(migrating.count == 1)
        for _ in 0..<4 { migrating.observe(turned, oneSide) }
        precondition(migrating.count == 2)
        migrating.interrupt()
        for _ in 0..<4 { migrating.observe(second, center) }
        for _ in 0..<4 { migrating.observe(turned, opposite) }
        precondition(migrating.count == 2)
        let roundTrip = try! JSONDecoder().decode(FaceProfile.self, from: JSONEncoder().encode(migrating.profile!))
        precondition(roundTrip.enrollmentReference?.matchesForEnrollment(turned) == true)
        precondition(roundTrip.enrollmentReference?.matchesForEnrollment(second) == false)
        precondition(!roundTrip.containsMatch(for: second), "matching texture must not bypass a different SFace identity")
        precondition(!roundTrip.containsMatch(for: a) && !roundTrip.containsMatch(for: invalid))
        let prior = FaceProfile(samples: [first, a, a, a])!
        precondition(prior.containsMatch(for: turned), "a 0.6.12 frontal embedding should recognize a new pose")
        var sameFace = FaceMatchRun(profiles: [prior])
        for _ in 1..<FaceMatchRun.requiredFrames { precondition(sameFace.observe(turned) == nil) }
        precondition(sameFace.observe(turned) == true)
        // Simulate a probe that is less frontal. No single secondary angle
        // may authorize it, and even a pair cannot replace the anchor.
        func rotated(_ radians: Float) -> FacePrint {
            var sample = b
            var unit = [Float](repeating: 0, count: 128)
            unit[0] = cos(radians)
            unit[1] = sin(radians)
            sample.enrollmentEmbedding = unit
            return sample
        }
        var supported = AngleEnrollment()
        for _ in 0..<4 { supported.observe(first, center) }
        for _ in 0..<2 { supported.observe(rotated(0.74), oneSide) }
        let oblique = rotated(1.0)
        precondition(!supported.profile!.containsMatch(for: oblique), "a single pose must not suffice")
        for _ in 0..<2 { supported.observe(rotated(0.79), up) }
        precondition(supported.profile!.containsMatch(for: oblique), "two verified angles should support a near match")
        precondition(!supported.profile!.containsMatch(for: rotated(1.35)), "retain the frontal identity floor")
        var identity = AngleEnrollment()
        identity.observe(a, center)
        identity.observe(b, center)
        identity.observe(a, center)
        identity.observe(a, center)
        precondition(identity.count == 0, "mixed frontal frames must not establish a reference")
        for _ in 0..<4 { identity.observe(a, center) }
        identity.observe(a, oneSide)
        for _ in 0..<3 { identity.observe(b, oneSide) }
        precondition(identity.count == 1 && identity.profile?.containsMatch(for: b) == false,
                     "continuous tracking must not admit another identity into an angle")
        for _ in 0..<4 { identity.observe(a, center) }
        for _ in 0..<2 { identity.observe(a, oneSide) }
        precondition(identity.count == 2, "original face can resume without losing saved angles")
        for _ in 0..<4 { enrollmentRun.observe(a, center) }
        for _ in 0..<2 { enrollmentRun.observe(a, up) }
        precondition(enrollmentRun.progress == 0.4, "looking up first must count")
        enrollmentRun.observe(nil, nil)
        precondition(enrollmentRun.progress == 0.4, "keep completed views when tracking is lost")
        for _ in 0..<4 { enrollmentRun.observe(b, center) }
        for _ in 0..<4 { enrollmentRun.observe(b, opposite) }
        precondition(enrollmentRun.progress == 0.4, "a different face must not resume enrollment")
        for _ in 0..<4 { enrollmentRun.observe(a, center) }
        for angle in [opposite, down, down, oneSide] {
            for _ in 0..<2 { enrollmentRun.observe(a, angle) }
        }
        precondition(enrollmentRun.progress == 1 && enrollmentRun.profile?.isValid == true)
        var gentle = AngleEnrollment()
        for _ in 0..<4 { gentle.observe(a, center) }
        for pose in [oneSide, opposite] {
            for _ in 0..<2 { gentle.observe(a, pose) }
        }
        for _ in 0..<4 { gentle.observe(a, FaceAngles(yaw: 2, pitch: 3)) }
        precondition(gentle.count == 3, "motion near neutral must not fill a new angle")
        gentle.observe(a, FaceAngles(yaw: 8, pitch: 6.3))
        gentle.observe(a, FaceAngles(yaw: 7, pitch: 5.2))
        precondition(gentle.count == 4, "gentle nod with natural sideways drift and jitter")
        for _ in 0..<4 { gentle.observe(a, FaceAngles(yaw: 8, pitch: 6.3)) }
        precondition(gentle.count == 4, "a repeated nod must not count twice")
        gentle.observe(a, FaceAngles(yaw: -3, pitch: -6.5))
        gentle.observe(a, FaceAngles(yaw: -3, pitch: 0))
        precondition(gentle.count == 4, "returning to neutral must discard an unfinished hold")
        gentle.observe(a, FaceAngles(yaw: -3, pitch: -6.5))
        gentle.observe(a, FaceAngles(yaw: -3, pitch: -5.5))
        precondition(gentle.count == 5 && gentle.profile?.isValid == true)
        // Small movements need a longer, uninterrupted hold from the same face.
        var small = AngleEnrollment()
        for _ in 0..<4 { small.observe(a, center) }
        let slightTurn = FaceAngles(yaw: 5.5, pitch: 1)
        for _ in 0..<2 { small.observe(a, slightTurn) }
        precondition(small.count == 1, "brief motion must not count")
        small.observe(b, slightTurn)
        for _ in 0..<2 { small.observe(a, slightTurn) }
        precondition(small.count == 1, "a mismatched frame breaks a small-angle hold")
        for _ in 0..<2 { small.observe(a, slightTurn) }
        precondition(small.count == 2, "a stable slight turn should be captured")
        for _ in 0..<4 { small.observe(a, FaceAngles(yaw: 5, pitch: 3)) }
        precondition(small.count == 2, "near-neutral movement must not count twice")
        small.interrupt()
        for _ in 0..<4 { small.observe(b, center) }
        let slightNod = FaceAngles(yaw: 1, pitch: 3.8)
        for _ in 0..<4 { small.observe(b, slightNod) }
        precondition(small.count == 2, "another person must not resume at a small angle")
        for _ in 0..<3 { small.observe(a, center) }
        for pose in [slightNod, FaceAngles(yaw: -6.5, pitch: 0), FaceAngles(yaw: 0, pitch: -4.8)] {
            for _ in 0..<4 { small.observe(a, pose) }
        }
        precondition(small.count == 5 && small.profile?.containsMatch(for: b) == false)
        var sweep = FramePacer(purpose: .enrollment)
        precondition((0..<30).filter { sweep.accept(Double($0) / 30) }.count == 15)
        var circle = AngleEnrollment(mode: .circle)
        let neutral = FaceAngles(yaw: 4, pitch: 6)
        func hold(_ x: Double, _ y: Double, _ sample: FacePrint, frames: Int = 2) {
            for _ in 0..<frames { circle.observe(sample, FaceAngles(yaw: neutral.yaw + x, pitch: neutral.pitch + y)) }
        }
        hold(0, 0, first, frames: 4)
        hold(2, 2, first, frames: 10)
        precondition(circle.count == 1 && circle.goal == 9 && circle.ring?.suggested == .up)
        hold(10, -8, second, frames: 4)
        hold(10, -8, first, frames: 1)
        circle.interrupt()
        hold(0, 0, second, frames: 4)
        hold(10, -8, first)
        precondition(circle.count == 1, "interruptions discard partial angles and require the original face")
        hold(0, 0, first, frames: 3)
        hold(10, -8, first)
        hold(11, -9, first)
        precondition(circle.count == 2 && circle.ring?.captured == [.upperLeft])
        hold(0, -10, second)
        hold(-11, -9, first)
        precondition(circle.count == 3 && circle.ring?.suggested == .right)
        for (x, y) in [(-15, 0), (-11, 9), (0, 10), (11, 9), (15, 0), (0, -10)] {
            hold(Double(x), Double(y), turned)
        }
        precondition(circle.count == 9 && circle.progress == 1 && circle.ring?.captured.count == 8)
        let encodedCircle = try! JSONEncoder().encode(circle.profile!)
        let decoded = try! JSONDecoder().decode(FaceProfile.self, from: encodedCircle)
        precondition(encodedCircle.count < 150_000 && decoded.isValid && !decoded.containsMatch(for: second))
        precondition(FaceProfile(samples: [first, second, first]) == nil)
        print("PASS · nine angles, fixed identity, interruption, legacy and multi-angle unlock")
        precondition(FacePIN("0123", confirming: "1230") == nil && FacePIN("123", confirming: "123") == nil)
        let pin = FacePIN("0123", confirming: "0123")
        precondition(pin != nil && pin!.matches("0123") && !pin!.matches("1230"))
        for invalid in ["123", "12345", "012345", "12a3", "１２３４"] {
            precondition(FacePIN(invalid) == nil)
        }
        let encodedPIN = try! JSONEncoder().encode(pin!)
        var oldItem = try! JSONSerialization.jsonObject(with: encodedPIN) as! [String: Any]
        oldItem.removeValue(forKey: "digits")
        let oldData = try! JSONSerialization.data(withJSONObject: oldItem)
        let legacyPIN = try! JSONDecoder().decode(FacePIN.self, from: oldData)
        precondition(!legacyPIN.isCurrent && !legacyPIN.matches("0123"))
        let stored = try! JSONEncoder().encode(profile)
        precondition((try! JSONDecoder().decode(FaceProfile.self, from: stored)).isValid)
        print("PASS · 2D texture, lighting offset, invalid frames, multi-frame comparison and profile round trip")
    }
}
