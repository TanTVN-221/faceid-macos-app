import CoreImage
import Foundation

/// Replay local AT&T portraits through the enrollment path. Repeating a still
/// supplies the hold duration only; this does not measure live tracking.
@main enum EnrollmentPhotoProbe {
    private struct Shot {
        let number: Int
        let face: FacePrint
        let pose: FaceAngles

        var isFrontal: Bool { abs(pose.yaw) <= 12 && abs(pose.pitch) <= 22 }
    }

    private static func hold(_ face: FacePrint, at pose: FaceAngles, in run: inout AngleEnrollment) {
        for _ in 0..<4 { run.observe(face, pose) }
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: enrollment-photo-probe <directory with 1-1.png through 40-10.png>")
            exit(2)
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let modelURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("SFace.mlmodelc")
        let analyzer = FaceAnalyzer(enrollmentModelURL: modelURL)
        var people = [[Shot]]()
        for person in 1...40 {
            var shots = [Shot]()
            for number in 1...10 {
                try autoreleasepool {
                    let url = directory.appendingPathComponent("\(person)-\(number).png")
                    guard let image = CIImage(contentsOf: url) else { throw CocoaError(.fileReadCorruptFile) }
                    let (face, _, pose) = try analyzer.evaluate(image, measurePose: true)
                    if let face, let pose { shots.append(Shot(number: number, face: face, pose: pose)) }
                }
            }
            people.append(shots)
        }

        var starts = 0, covered = 0, finished = 0
        var otherPairs = 0, mixed = 0
        for (index, shots) in people.enumerated() {
            let fronts = shots.filter(\.isFrontal)
            for front in fronts {
                starts += 1
                var geometry = AngleEnrollment(), verified = AngleEnrollment()
                hold(front.face, at: front.pose, in: &geometry)
                hold(front.face, at: front.pose, in: &verified)
                for shot in shots {
                    hold(front.face, at: shot.pose, in: &geometry)
                    hold(shot.face, at: shot.pose, in: &verified)
                }
                if geometry.count == 5 { covered += 1 }
                if verified.count == 5 { finished += 1 }
            }
            guard let front = fronts.first else { continue }
            var owner = AngleEnrollment()
            hold(front.face, at: front.pose, in: &owner)
            for (otherIndex, others) in people.enumerated() where index != otherIndex {
                for shot in others {
                    var geometry = owner
                    hold(front.face, at: shot.pose, in: &geometry)
                    guard geometry.count > 1 else { continue }
                    otherPairs += 1
                    var verified = owner
                    hold(shot.face, at: shot.pose, in: &verified)
                    if verified.count > 1 { mixed += 1 }
                }
            }
        }
        print("Frontal starts: \(starts), five poses available: \(covered), five verified: \(finished)")
        print("Other-person photos accepted at eligible poses: \(mixed)/\(otherPairs)")
        guard starts >= 330, covered >= 26, finished * 5 >= covered * 4, otherPairs >= 13_210, mixed == 0 else { exit(1) }

        // Enroll only from photos 1–5. Never reuse a photo from the evaluation set.
        // These portraits do not necessarily contain every sector of a circle.
        var actual = 0, frontal = 0, attempts = 0, falseMatches = 0, comparisons = 0
        var eligible = 0, accepted = 0, participants = 0, directions = 0
        for (index, shots) in people.enumerated() {
            let training = shots.filter { $0.number <= 5 }
            guard let front = training.first(where: \.isFrontal) else { continue }
            var scan = AngleEnrollment(mode: .circle)
            hold(front.face, at: front.pose, in: &scan)
            let initial = scan
            for shot in training { hold(shot.face, at: shot.pose, in: &scan) }
            guard let profile = scan.profile else { exit(1) }
            participants += 1
            directions += scan.count - 1
            for (other, photos) in people.enumerated() {
                for shot in photos where shot.number > 5 {
                    let matches = profile.containsMatch(for: shot.face)
                    if index == other {
                        attempts += 1
                        if front.face.matchesForEnrollment(shot.face) { frontal += 1 }
                        if matches { actual += 1 }
                    } else {
                        comparisons += 1
                        if matches { falseMatches += 1 }
                        var geometry = initial
                        hold(front.face, at: shot.pose, in: &geometry)
                        guard geometry.count > 1 else { continue }
                        eligible += 1
                        var swapped = initial
                        hold(shot.face, at: shot.pose, in: &swapped)
                        if swapped.count > 1 { accepted += 1 }
                    }
                }
            }
        }
        print("Circle: \(participants) profiles, \(directions) additional directions. Held out: frontal \(frontal)/\(attempts), multi-angle \(actual)/\(attempts)")
        print("Other people: matched \(falseMatches)/\(comparisons), enrolled \(accepted)/\(eligible)")
        guard participants >= 38, directions >= 40, attempts >= 180, actual >= frontal, actual * 10 >= attempts * 9,
              comparisons > 7000, falseMatches == 0, eligible > 3000, accepted == 0 else { exit(1) }
    }
}
