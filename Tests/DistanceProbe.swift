import CoreImage
import Foundation

/// Replays the project's padded AT&T test images at two sizes. No webcam or Keychain access.
@main enum DistanceProbe {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: distance-probe <directory with 1-1.png through 40-2.png>")
            exit(2)
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let analyzer = FaceAnalyzer()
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

        var references = [Int: FacePrint]()
        for person in 1...40 { references[person] = try printAtWidth(520, person: person, shot: 1) }
        var resizedMatches = 0, secondShotMatches = 0, wrongMatches = 0, otherPairs = 0
        for (person, reference) in references {
            for shot in 1...2 {
                guard let probe = try printAtWidth(250, person: person, shot: shot) else { continue }
                if reference.matches(probe) {
                    if shot == 1 { resizedMatches += 1 } else { secondShotMatches += 1 }
                }
                for (other, template) in references where other != person {
                    otherPairs += 1
                    if template.matches(probe) { wrongMatches += 1 }
                }
            }
        }
        print("Matched resized references: \(resizedMatches)/40, separate photo: \(secondShotMatches)/40, other identities: \(wrongMatches)/\(otherPairs)")
        guard resizedMatches >= 36, secondShotMatches >= 15, otherPairs >= 2900, wrongMatches == 0 else { exit(1) }
    }
}
