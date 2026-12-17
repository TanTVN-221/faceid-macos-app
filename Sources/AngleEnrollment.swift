import Foundation

/// Degrees from the unmirrored camera image. Positive pitch means looking down.
struct FaceAngles {
    let yaw: Double
    let pitch: Double
}

struct AngleEnrollment {
    enum Mode: Hashable {
        case circle, five
        var goal: Int { self == .circle ? 9 : 5 }
    }

    // Clockwise in the mirrored preview. The first stored template stays frontal.
    enum ViewAngle: Int, CaseIterable {
        case front = -1, up, upperRight, right, lowerRight, down, lowerLeft, left, upperLeft

        var guide: String {
            switch self {
            case .front: return uiText("Nhìn thẳng vào camera", "Look straight at the camera")
            case .up: return uiText("Nâng nhẹ cằm", "Lift your chin slightly")
            case .upperRight: return uiText("Quay sang phải và nâng nhẹ cằm", "Turn right and lift your chin slightly")
            case .right: return uiText("Quay nhẹ sang phải", "Turn slightly right")
            case .lowerRight: return uiText("Quay sang phải và hạ nhẹ cằm", "Turn right and lower your chin slightly")
            case .down: return uiText("Hạ nhẹ cằm", "Lower your chin slightly")
            case .lowerLeft: return uiText("Quay sang trái và hạ nhẹ cằm", "Turn left and lower your chin slightly")
            case .left: return uiText("Quay nhẹ sang trái", "Turn slightly left")
            case .upperLeft: return uiText("Quay sang trái và nâng nhẹ cằm", "Turn left and lift your chin slightly")
            }
        }
    }

    struct Ring: Equatable {
        let captured: Set<ViewAngle>
        let suggested: ViewAngle?
        let position: Double?  // Radians clockwise from 12 o'clock.
    }

    let mode: Mode
    private let existingReference: FacePrint?
    init(mode: Mode = .five, existingReference: FacePrint? = nil) {
        self.mode = mode
        self.existingReference = existingReference
    }

    private var saved = [ViewAngle: [FacePrint]]()
    private var lastCaptured: ViewAngle = .front
    private var neutral = FaceAngles(yaw: 0, pitch: 0)
    private var lastPose: FaceAngles?
    private var target: ViewAngle?
    private var requiredFrames = 4
    private var held = [FacePrint]()
    private var heldAngles = [FaceAngles]()
    private var needsConfirmation = false
    private var needsCloserPose = false
    private var matchedFrontFrames = 0

    var count: Int { saved.count }
    var goal: Int { mode.goal }
    var ring: Ring? {
        guard mode == .circle, saved[.front] != nil else { return nil }
        let captured = Set(saved.keys).subtracting([.front])
        let next = (1...8).compactMap { ViewAngle(rawValue: (lastCaptured.rawValue + $0) % 8) }
            .first { !captured.contains($0) }
        let motion = lastPose.map(offset)
        let position = motion.flatMap { $0.radius >= 0.45 ? $0.angle : nil }
        return Ring(captured: captured, suggested: needsConfirmation ? nil : target ?? next,
                    position: needsConfirmation || needsCloserPose ? nil : position)
    }

    var progress: Double {
        let fraction = Double(held.count) / Double(requiredFrames)
        return (Double(count) + fraction) / Double(goal)
    }
    var profile: FaceProfile? {
        guard saved[.front] != nil else { return nil }
        return FaceProfile(samples: ViewAngle.allCases.flatMap { saved[$0] ?? [] })
    }
    var guide: String {
        if needsConfirmation { return uiText("Nhìn thẳng lại để tiếp tục các góc đã thu", "Face the camera again to continue") }
        if needsCloserPose { return uiText("Quay nhẹ về chính diện để đối chiếu khuôn mặt.", "Turn slightly toward the camera so your face can be verified.") }
        if mode == .circle {
            if count == goal { return uiText("Đã thu đủ 9 góc", "All 9 angles captured") }
            if target != nil { return uiText("Giữ yên một chút…", "Hold for a moment…") }
            if let pose = lastPose, count > 0, !withinRange(pose) {
                return uiText("Quay nhẹ về giữa, mắt hướng vào màn hình", "Turn back slightly and keep looking at the screen")
            }
            return (ring?.suggested ?? .front).guide
        }
        if target == .down { return uiText("Đã thấy góc cúi, giữ yên một chút…", "Chin down. Hold still for a moment…") }
        if target == .up { return uiText("Đã thấy góc ngẩng, giữ yên một chút…", "Chin up. Hold still for a moment…") }
        if target != nil { return uiText("Đúng hướng rồi, giữ một chút…", "Hold that angle for a moment…") }
        if saved[.front] == nil { return uiText("Nhìn thẳng vào camera", "Look straight at the camera") }
        if saved[.left] == nil && saved[.right] == nil { return uiText("Quay nhẹ sang một bên", "Turn slightly to one side") }
        if saved[.left] == nil || saved[.right] == nil { return uiText("Nhìn về giữa, rồi quay nhẹ sang bên còn lại.", "Face forward, then turn slightly to the other side.") }
        if saved[.down] == nil || saved[.up] == nil {
            let down = saved[.down] == nil
            if let pose = lastPose {
                if abs(pose.yaw - neutral.yaw) > 16 {
                    return down ? uiText("Quay mặt về giữa rồi gật nhẹ xuống", "Face forward, then nod slightly") : uiText("Quay mặt về giữa rồi nâng nhẹ cằm", "Face forward, then lift your chin slightly")
                }
                if (pose.pitch - neutral.pitch) * (down ? 1 : -1) > 30 {
                    return down ? uiText("Bạn đã cúi hơi sâu. Nâng cằm lên một chút.", "Lift your chin a little.") : uiText("Bạn đã ngẩng hơi cao. Hạ cằm một chút.", "Lower your chin a little.")
                }
            }
            return down ? uiText("Gật nhẹ xuống như khi gật đầu đồng ý", "Nod gently") : uiText("Nâng nhẹ cằm, mắt vẫn hướng về màn hình", "Lift your chin and keep looking at the screen")
        }
        return uiText("Đã thu đủ năm góc mặt", "All five angles captured")
    }

    mutating func interrupt() {
        clearHold()
        lastPose = nil
        needsCloserPose = false
        needsConfirmation = saved[.front] != nil
        matchedFrontFrames = 0
    }

    mutating func observe(_ sample: FacePrint?, _ pose: FaceAngles?) {
        guard count < goal else { return }
        guard let sample, let pose, pose.yaw.isFinite, pose.pitch.isFinite else {
            interrupt()
            return
        }
        lastPose = pose
        if needsConfirmation {
            let centered = abs(pose.yaw - neutral.yaw) <= 10 && abs(pose.pitch - neutral.pitch) <= 8
            guard centered, saved[.front]?.first?.matchesForEnrollment(sample) == true else {
                matchedFrontFrames = 0
                return
            }
            matchedFrontFrames += 1
            if matchedFrontFrames >= 3 { needsConfirmation = false }
            return
        }
        needsCloserPose = false
        guard let (angle, frames) = classify(pose), saved[angle] == nil else {
            clearHold()
            return
        }
        if target != angle {
            clearHold()
            target = angle
            requiredFrames = frames
        }
        // Use a fixed frontal reference. Matching the previous frame instead would
        // allow gradual drift, and checking pose alone would accept a change of face.
        let reference = saved[.front]?.first ?? existingReference ?? held.first
        // A legacy profile has no embedding. During migration, also compare
        // the four live frontal embeddings with the first one in this hold.
        let migrating = angle == .front && existingReference != nil && existingReference?.enrollmentEmbedding == nil
        if reference?.matchesForEnrollment(sample) == false ||
            (migrating && held.first?.matchesForEnrollment(sample) == false) {
            clearHold()
            needsCloserPose = true
            return
        }
        held.append(sample)
        heldAngles.append(pose)
        guard held.count == requiredFrames else { return }
        if angle == .front {
            // Keep the original reference across profile updates.
            if var anchor = existingReference {
                // All frontal frames passed the old anchor. Bind only the new
                // descriptor to it; keep its original texture across updates.
                if anchor.enrollmentEmbedding == nil { anchor.enrollmentEmbedding = held[0].enrollmentEmbedding }
                held[0] = anchor
            }
            let n = Double(heldAngles.count)
            neutral = FaceAngles(yaw: heldAngles.map(\.yaw).reduce(0,+) / n,
                                 pitch: heldAngles.map(\.pitch).reduce(0,+) / n)
        }
        // Four frontal samples plus up to eight others fit the existing format.
        var templates = angle == .front ? held : Array(held.suffix(mode == .circle ? 1 : 2))
        // One embedding per direction. Consecutive frames of the same hold
        // can never count as two independent angles when unlocking.
        for index in templates.indices.dropFirst() {
            templates[index].enrollmentEmbedding = nil
        }
        saved[angle] = templates
        lastCaptured = angle
        clearHold()
    }

    // Normalize the smaller vertical range of comfortable head motion. Yaw
    // is measured on the unmirrored frame, while the preview is mirrored.
    private func offset(_ pose: FaceAngles) -> (radius: Double, angle: Double) {
        let x = (neutral.yaw - pose.yaw) / 12
        let y = (neutral.pitch - pose.pitch) / 9
        return (hypot(x, y), atan2(x, y))
    }

    private func withinRange(_ pose: FaceAngles) -> Bool {
        abs(pose.yaw - neutral.yaw) <= 35 && abs(pose.pitch - neutral.pitch) <= 30
    }

    private func classify(_ pose: FaceAngles) -> (ViewAngle, Int)? {
        if saved[.front] == nil {
            return abs(pose.yaw) <= 12 && abs(pose.pitch) <= 22 ? (.front, 4) : nil
        }
        if mode == .circle {
            let motion = offset(pose)
            guard withinRange(pose), motion.radius >= 0.60 else { return nil }
            let sector = (Int((motion.angle * 4 / .pi).rounded()) + 8) % 8
            guard let angle = ViewAngle(rawValue: sector) else { return nil }
            return (angle, motion.radius >= 0.9 ? 2 : 4)
        }
        let yaw = pose.yaw - neutral.yaw
        let pitch = pose.pitch - neutral.pitch
        func direction(minTurn: Double, minNod: Double) -> ViewAngle? {
            let turn = (minTurn...35).contains(abs(yaw)) && abs(pitch) <= 14
            let nod = (minNod...30).contains(abs(pitch)) && abs(yaw) <= 16
            if nod && (!turn || abs(pitch) / minNod >= abs(yaw) / minTurn) {
                return pitch > 0 ? .down : .up
            }
            if turn { return yaw > 0 ? .left : .right }
            return nil
        }
        if let angle = direction(minTurn: 10, minNod: 6) { return (angle, 2) }
        // A nod can drift sideways as it settles. Finish that short hold when
        // the same signed movement is still present and neither axis is strong.
        if let target, target == (pitch > 0 ? .down : .up),
           (3.5...30).contains(abs(pitch)), abs(yaw) <= 16 { return (target, requiredFrames) }
        if let target, target == (yaw > 0 ? .left : .right),
           (5...35).contains(abs(yaw)), abs(pitch) <= 14 { return (target, requiredFrames) }
        if let angle = direction(minTurn: 5, minNod: 3.5) { return (angle, 4) }
        return nil
    }

    private mutating func clearHold() {
        target = nil
        held.removeAll(keepingCapacity: true)
        heldAngles.removeAll(keepingCapacity: true)
    }
}
