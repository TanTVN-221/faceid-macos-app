import CoreImage
import CoreML
import Vision

/// Each capture queue owns its encoder and reuses the model and input buffer.
final class EnrollmentEncoder {
    private let modelURL: URL?
    private var model: MLModel?
    private var pixels: CVPixelBuffer?
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(modelURL: URL?) { self.modelURL = modelURL }

    func embedding(image: CIImage, face: VNFaceObservation, eyes: [CGPoint]) throws -> [Float]? {
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            (region?.normalizedPoints ?? []).map { p in
                let box = face.boundingBox, rect = image.extent
                return CGPoint(x: rect.minX + (box.minX + p.x * box.width) * rect.width,
                               y: rect.minY + (box.minY + p.y * box.height) * rect.height)
            }
        }
        let mouth = points(face.landmarks?.outerLips)
        guard let left = mouth.min(by: { $0.x < $1.x }), let right = mouth.max(by: { $0.x < $1.x }),
              let nose = points(face.landmarks?.noseCrest).min(by: { $0.y < $1.y }),
              let transform = Self.alignment(eyes.sorted { $0.x < $1.x } + [nose, left, right]) else { return nil }
        if model == nil {
            guard let modelURL else { throw CocoaError(.fileNoSuchFile) }
            model = try MLModel(contentsOf: modelURL)
        }
        if pixels == nil {
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
            guard CVPixelBufferCreate(nil, 112, 112, kCVPixelFormatType_32BGRA, attributes, &pixels) == kCVReturnSuccess
            else { throw CocoaError(.coderInvalidValue) }
        }
        guard let pixels, let model else { throw CocoaError(.coderInvalidValue) }
        FaceAnalyzer.renderContext.render(image.transformed(by: transform), to: pixels,
                                         bounds: CGRect(x: 0, y: 0, width: 112, height: 112), colorSpace: colorSpace)
        let input = try MLDictionaryFeatureProvider(dictionary: ["data": MLFeatureValue(pixelBuffer: pixels)])
        let result = try model.prediction(from: input)
        guard let array = result.featureValue(for: "fc1")?.multiArrayValue, array.count == 128 else {
            throw CocoaError(.coderInvalidValue)
        }
        let vector = (0..<array.count).map { array[$0].floatValue }
        let norm = sqrt(vector.reduce(Float.zero) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0 else { return nil }
        return vector.map { $0 / norm }
    }

    // Least-squares similarity transform to SFace's five 112px landmarks.
    // Core Image coordinates start at the lower left.
    private static func alignment(_ points: [CGPoint]) -> CGAffineTransform? {
        let target = [CGPoint(x: 38.2946, y: 112 - 51.6963), CGPoint(x: 73.5318, y: 112 - 51.5014),
                      CGPoint(x: 56.0252, y: 112 - 71.7366), CGPoint(x: 41.5493, y: 112 - 92.3655),
                      CGPoint(x: 70.7299, y: 112 - 92.2041)]
        func center(_ group: [CGPoint]) -> CGPoint {
            CGPoint(x: group.map(\.x).reduce(0, +) / CGFloat(group.count),
                    y: group.map(\.y).reduce(0, +) / CGFloat(group.count))
        }
        let sourceCenter = center(points), destCenter = center(target)
        var dot: CGFloat = 0, cross: CGFloat = 0, length: CGFloat = 0
        for (point, targetPoint) in zip(points, target) {
            let x = point.x - sourceCenter.x, y = point.y - sourceCenter.y
            let u = targetPoint.x - destCenter.x, v = targetPoint.y - destCenter.y
            dot += x * u + y * v
            cross += x * v - y * u
            length += x * x + y * y
        }
        guard length > 0 else { return nil }
        let a = dot / length, b = cross / length
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: destCenter.x - a * sourceCenter.x + b * sourceCenter.y,
                                 ty: destCenter.y - b * sourceCenter.x - a * sourceCenter.y)
    }
}
