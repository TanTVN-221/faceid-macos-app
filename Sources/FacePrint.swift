import Foundation

/// Spatial histograms of local binary patterns and gradient orientations on an eye-aligned face.
struct FacePrint: Codable {
    static let side = 72
    static let threshold = 0.17  // Experimental chi-square distance, not a biometric security threshold.
    private static let bins = 59
    private static let groups: [Int] = {
        var next = 0
        return (0..<256).map { code in
            let rotated = ((code << 1) & 255) | (code >> 7)
            guard (rotated ^ code).nonzeroBitCount <= 2 else { return 58 }
            defer { next += 1 }
            return next
        }
    }()
    // Absent in existing Keychain profiles and in standard-size samples.
    private let compact: Bool?
    // Normalized SFace vector. Keep the original Keychain field name for compatibility.
    var enrollmentEmbedding: [Float]?
    private let values: [UInt8]
    private let gradients: [UInt8]
    var isValid: Bool {
        guard values.count == 36 * Self.bins, gradients.count == 36 * 9 else { return false }
        guard let vector = enrollmentEmbedding else { return true }
        return vector.count == 128 && (0.99...1.01).contains(vector.reduce(Float.zero) { $0 + $1 * $1 })
    }

    init?(pixels: [UInt8], compact: Bool = false) {
        self.compact = compact ? true : nil
        let n = Self.side
        guard pixels.count == n*n, let low = pixels.min(), let high = pixels.max(),
              Int(high) - Int(low) >= 24 else { return nil }
        let offsets = [-n-1, -n, -n+1, 1, n+1, n, n-1, -1]
        var counts = [UInt8](repeating: 0, count: 36 * Self.bins)
        var directions = [Double](repeating: 0, count: 36 * 9)
        for y in 1..<(n-1) {
            for x in 1..<(n-1) {
                let center = y*n+x
                var code = 0
                for (bit, offset) in offsets.enumerated() where pixels[center+offset] >= pixels[center] {
                    code |= 1 << bit
                }
                let cell = (y / 12) * 6 + x / 12
                counts[cell * Self.bins + Self.groups[code]] += 1
                let dx = Double(pixels[center+1]) - Double(pixels[center-1])
                let dy = Double(pixels[center+n]) - Double(pixels[center-n])
                let angle = atan2(dy, dx) / .pi
                let bin = (angle - floor(angle)) * 9
                let lower = Int(bin) % 9
                let fraction = bin - floor(bin)
                let magnitude = hypot(dx, dy)
                directions[cell * 9 + lower] += magnitude * (1 - fraction)
                directions[cell * 9 + (lower+1)%9] += magnitude * fraction
            }
        }
        values = counts
        var normalized = [UInt8]()
        for start in stride(from: 0, to: directions.count, by: 9) {
            let cell = directions[start..<start+9]
            let total = max(cell.reduce(0,+), 1)
            normalized += cell.map { UInt8(clamping: Int((255 * $0 / total).rounded())) }
        }
        gradients = normalized
    }

    func matches(_ other: Self) -> Bool {
        let limit = compact == true || other.compact == true ? 0.14 : Self.threshold
        return distance(to: other) <= limit
    }

    fileprivate static let minimumSimilarity: Float = 0.60

    fileprivate func similarity(to other: Self) -> Float? {
        guard let reference = enrollmentEmbedding, let candidate = other.enrollmentEmbedding,
              isValid, other.isValid else { return nil }
        return zip(reference, candidate).reduce(Float.zero) { $0 + $1.0 * $1.1 }
    }

    func matchesForEnrollment(_ other: Self) -> Bool {
        guard enrollmentEmbedding != nil else { return distance(to: other) <= 0.135 }
        guard let score = similarity(to: other) else { return false }
        return score >= Self.minimumSimilarity
    }

    func distance(to other: Self) -> Double {
        guard isValid, other.isValid else { return .infinity }
        var sum = 0.0
        for (left, right) in zip(values, other.values) where left != right {
            let a = Double(left), b = Double(right)
            sum += (a-b)*(a-b)/(a+b)
        }
        let texture = sum / (2 * Double((Self.side-2)*(Self.side-2)))
        var directionSum = 0.0
        for (left, right) in zip(gradients, other.gradients) where left != right {
            let a = Double(left), b = Double(right)
            directionSum += (a-b)*(a-b)/(a+b)
        }
        let edges = directionSum / (2 * 36 * 255)
        return (texture + edges) / 2
    }
}

struct FaceProfile: Codable {
    private var version: Int
    private(set) var allowedApps: Set<String>?

    // Older builds reject v2 instead of silently ignoring a restricted profile's rules.
    mutating func setAccess(_ apps: Set<String>?) {
        allowedApps = apps
        version = apps == nil ? 1 : 2
    }

    func allows(_ app: String) -> Bool {
        allowedApps?.contains(app) ?? (version == 1)
    }

    private let samples: [FacePrint]
    var enrollmentReference: FacePrint? { samples.first }
    var pin: FacePIN?
    var isValid: Bool {
        guard version == (allowedApps == nil ? 1 : 2), (3...12).contains(samples.count), samples.allSatisfy({ $0.isValid }),
              let anchor = samples.first else { return false }
        return samples.dropFirst().allSatisfy {
            $0.enrollmentEmbedding == nil || (anchor.enrollmentEmbedding != nil && anchor.matchesForEnrollment($0))
        }
    }

    init?(samples: [FacePrint]) {
        version = 1
        self.samples = samples
        if !isValid { return nil }
    }

    func containsMatch(for candidate: FacePrint) -> Bool {
        guard let anchor = samples.first else { return false }
        // Only profiles predating SFace can use the legacy texture matcher.
        guard anchor.enrollmentEmbedding != nil else { return samples.contains { candidate.matches($0) } }
        guard let score = anchor.similarity(to: candidate) else { return false }
        if score >= FacePrint.minimumSimilarity { return true }
        // For an oblique view require both a plausible frontal match and
        // two independently enrolled directions above the enrollment threshold.
        guard score >= 0.50 else { return false }
        var supporters = 0
        for sample in samples.dropFirst() {
            if let similarity = sample.similarity(to: candidate), similarity >= FacePrint.minimumSimilarity {
                supporters += 1
                if supporters == 2 { return true }
            }
        }
        return false
    }

    func matches(_ probe: [FacePrint]) -> Bool {
        guard isValid, probe.count >= 3 else { return false }
        let close = probe.filter(containsMatch).count
        return close * 3 >= probe.count * 2
    }
}

/// An unlock requires one registered profile to match every frame in the same uninterrupted scan.
struct FaceMatchRun {
    static let requiredFrames = 12
    let profiles: [FaceProfile]
    private var streaks: [Int]
    private var consecutiveMisses = 0
    private(set) var count = 0

    init(profiles: [FaceProfile]) {
        self.profiles = profiles
        streaks = Array(repeating: 0, count: profiles.count)
    }

    mutating func observe(_ frame: FacePrint?) -> Bool? {
        guard !profiles.isEmpty else { return false }
        guard let frame else {
            streaks = Array(repeating: 0, count: profiles.count)
            count = 0
            consecutiveMisses = 0
            return nil
        }
        count = 0
        for index in profiles.indices {
            streaks[index] = profiles[index].containsMatch(for: frame) ? streaks[index] + 1 : 0
            count = max(count, streaks[index])
        }
        consecutiveMisses = count == 0 ? consecutiveMisses + 1 : 0
        if count >= Self.requiredFrames { return true }
        return consecutiveMisses >= Self.requiredFrames ? false : nil
    }
}
