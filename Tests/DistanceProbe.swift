import CoreImage
import Foundation

/// Replays the project's padded AT&T test images at two sizes. No webcam or Keychain access.
@main enum DistanceProbe {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: distance-probe <directory with 1-1.png through 40-10.png>")
            exit(2)
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let modelURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("SFace.mlmodelc")
        let analyzer = FaceAnalyzer(enrollmentModelURL: modelURL)
        let renderer = CIContext(options: [.cacheIntermediates: false])
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let background = CIImage(color: CIColor(red: 0.35, green: 0.35, blue: 0.35)).cropped(to: frame)
        func printAtWidth(_ width: CGFloat, person: Int, shot: Int) throws -> FacePrint? {
            let file = directory.appendingPathComponent("\(person)-\(shot).png")
            guard let image = CIImage(contentsOf: file) else { throw CocoaError(.fileReadCorruptFile) }
            let scale = width / image.extent.width
            let position = CGAffineTransform(translationX: (frame.width - width) / 2,
                                             y: (frame.height - image.extent.height * scale) / 2)
            let testFrame = image.transformed(by: position.scaledBy(x: scale, y: scale)).composited(over: background)
            guard let bitmap = renderer.createCGImage(testFrame, from: frame) else { throw CocoaError(.coderInvalidValue) }
            return try analyzer.evaluate(CIImage(cgImage: bitmap)).0
        }

        // Mimic a 0.6.12 profile with one frontal embedding. Only shot 1
        // is used for the reference. Count undetected shots as missed matches.
        var references = [Int: FaceProfile]()
        for person in 1...40 {
            guard let face = try printAtWidth(520, person: person, shot: 1) else { continue }
            var texture = face
            texture.enrollmentEmbedding = nil
            references[person] = FaceProfile(samples: [face, texture, texture, texture])
        }
        var resized = 0, matched = 0, baseline = 0, wrong = 0, pairs = 0, baselineWrong = 0
        for (person, profile) in references {
            for shot in 1...10 {
                guard let probe = try autoreleasepool(invoking: { try printAtWidth(250, person: person, shot: shot) }) else { continue }
                guard probe.enrollmentEmbedding != nil else {
                    print("FAIL · unlock did not produce a descriptor")
                    exit(1)
                }
                if shot == 1 {
                    if profile.containsMatch(for: probe) { resized += 1 }
                    continue
                }
                if profile.enrollmentReference!.matches(probe) { baseline += 1 }
                if profile.containsMatch(for: probe) { matched += 1 }
                for (other, otherProfile) in references where other != person {
                    pairs += 1
                    if otherProfile.enrollmentReference!.matches(probe) { baselineWrong += 1 }
                    if otherProfile.containsMatch(for: probe) { wrong += 1 }
                }
            }
        }
        print("Resized reference: \(resized)/40. Separate photos at smaller size: texture \(baseline)/360, current \(matched)/360")
        print("Other identities: texture \(baselineWrong)/\(pairs), current \(wrong)/\(pairs)")
        guard resized >= 36, matched >= 330, matched > baseline, pairs >= 13_000, wrong == 0 else { exit(1) }
    }
}
