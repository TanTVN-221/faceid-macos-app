import Foundation

/// Degrees from the unmirrored camera image. Positive pitch means looking down.
struct FaceAngles {
    let yaw: Double
    let pitch: Double
}

struct AngleEnrollment {
    private enum ViewAngle: CaseIterable {
        case front, sideA, sideB, down, up
    }

    private let existingReference: FacePrint?
    init(existingReference: FacePrint? = nil) {
        self.existingReference = existingReference
    }

    private var saved = [ViewAngle: [FacePrint]]()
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
    var progress: Double {
        let fraction = Double(held.count) / Double(requiredFrames)
        return (Double(count) + fraction) / 5
    }
    var profile: FaceProfile? {
        guard saved[.front] != nil else { return nil }
        return FaceProfile(samples: ViewAngle.allCases.flatMap { saved[$0] ?? [] })
    }
    var guide: String {
        if needsConfirmation { return uiText("Nhìn thẳng lại để tiếp tục các góc đã thu", "Face the camera again to continue") }
        if needsCloserPose { return uiText("Quay nhẹ về chính diện để đối chiếu khuôn mặt.", "Turn slightly toward the camera so your face can be verified.") }
        if target == .down { return uiText("Đã thấy góc cúi, giữ yên một chút…", "Chin down. Hold still for a moment…") }
        if target == .up { return uiText("Đã thấy góc ngẩng, giữ yên một chút…", "Chin up. Hold still for a moment…") }
        if target != nil { return uiText("Đúng hướng rồi, giữ một chút…", "Hold that angle for a moment…") }
        if saved[.front] == nil { return uiText("Nhìn thẳng vào camera", "Look straight at the camera") }
        if saved[.sideA] == nil && saved[.sideB] == nil { return uiText("Quay nhẹ sang một bên", "Turn slightly to one side") }
        if saved[.sideA] == nil || saved[.sideB] == nil { return uiText("Nhìn về giữa, rồi quay nhẹ sang bên còn lại.", "Face forward, then turn slightly to the other side.") }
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
        guard count < 5 else { return }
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
        // Extra small-motion frames confirm the pose. Keep the same number
        // of templates per angle and the existing 12-sample profile format.
        var templates = angle == .front ? held : Array(held.suffix(2))
        // Only the frontal anchor needs an embedding for future updates.
        for index in templates.indices where angle != .front || index != 0 {
            templates[index].enrollmentEmbedding = nil
        }
        saved[angle] = templates
        clearHold()
    }

    private func classify(_ pose: FaceAngles) -> (ViewAngle, Int)? {
        if saved[.front] == nil {
            return abs(pose.yaw) <= 12 && abs(pose.pitch) <= 22 ? (.front, 4) : nil
        }
        let yaw = pose.yaw - neutral.yaw
        let pitch = pose.pitch - neutral.pitch
        func direction(minTurn: Double, minNod: Double) -> ViewAngle? {
            let turn = (minTurn...35).contains(abs(yaw)) && abs(pitch) <= 14
            let nod = (minNod...30).contains(abs(pitch)) && abs(yaw) <= 16
            if nod && (!turn || abs(pitch) / minNod >= abs(yaw) / minTurn) {
                return pitch > 0 ? .down : .up
            }
            if turn { return yaw > 0 ? .sideA : .sideB }
            return nil
        }
        if let angle = direction(minTurn: 10, minNod: 6) { return (angle, 2) }
        // A nod can drift sideways as it settles. Finish that short hold when
        // the same signed movement is still present and neither axis is strong.
        if let target, target == (pitch > 0 ? .down : .up),
           (3.5...30).contains(abs(pitch)), abs(yaw) <= 16 { return (target, requiredFrames) }
        if let target, target == (yaw > 0 ? .sideA : .sideB),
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
