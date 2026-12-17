import CoreImage
import Vision

final class FaceAnalyzer {
    static let renderContext = CIContext(options: [.cacheIntermediates: false])

    private let encoder: EnrollmentEncoder

    init(enrollmentModelURL: URL? = Bundle.main.url(forResource: "SFace", withExtension: "mlmodelc")) {
        encoder = EnrollmentEncoder(modelURL: enrollmentModelURL)
    }

    func evaluate(_ image: CIImage, measurePose: Bool = false) throws -> (FacePrint?, String, FaceAngles?) {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(ciImage: image, orientation: .up)
        try handler.perform([request])
        let faces = request.results ?? []
        guard faces.count == 1, let face = faces.first else {
            return (nil, faces.isEmpty ? uiText("Đưa khuôn mặt vào vòng quét", "Move your face into the frame") : uiText("Chỉ giữ một khuôn mặt trong khung", "Keep just one face in the frame"), nil)
        }
        let box = face.boundingBox
        guard abs(box.midX - 0.5) < 0.15, abs(box.midY - 0.5) < 0.20,
              let left = eye(face.landmarks?.leftEye, face, image.extent),
              let right = eye(face.landmarks?.rightEye, face, image.extent) else {
            return (nil, uiText("Giữ khuôn mặt giữa khung để camera thấy rõ hai mắt", "Center your face so both eyes are visible"), nil)
        }
        // Gate on the actual source detail between the eyes, not the fraction
        // of a wide-angle camera frame occupied by the face.
        guard hypot(right.x - left.x, right.y - left.y) >= 24 else {
            return (nil, uiText("Hãy ngồi gần camera hơn một chút.", "Move a little closer to the camera."), nil)
        }
        guard var print = descriptor(image, left, right, compact: box.width <= 0.17) else {
            return (nil, uiText("Giữ yên để camera thấy rõ khuôn mặt.", "Hold still so the camera can see your face clearly."), nil)
        }
        // Compare and unlock need exactly the same alignment and vector as enrollment.
        guard let embedding = try encoder.embedding(image: image, face: face, eyes: [left, right]) else {
            return (nil, uiText("Nhìn về camera để thấy rõ mắt, mũi và miệng.", "Face the camera so your eyes, nose and mouth are visible."), nil)
        }
        print.enrollmentEmbedding = embedding
        guard measurePose else { return (print, uiText("Giữ yên khuôn mặt", "Hold still"), nil) }
        let orientation = VNDetectFaceRectanglesRequest()
        orientation.revision = VNDetectFaceRectanglesRequestRevision3
        // Landmark detection can cache a revision-2 observation without pitch on its handler.
        try VNImageRequestHandler(ciImage: image, orientation: .up).perform([orientation])
        guard let observations = orientation.results, observations.count == 1,
              let head = observations.first,
              let yaw = head.yaw?.doubleValue, let pitch = head.pitch?.doubleValue else {
            return (nil, uiText("Giữ khuôn mặt trong khung để đo góc quay", "Keep your face in the frame to measure the angle"), nil)
        }
        let shared = box.intersection(head.boundingBox)
        let area = box.width * box.height
        guard !shared.isNull, shared.width * shared.height >= 0.5 * area else {
            return (nil, uiText("Giữ khuôn mặt ở giữa khung", "Center your face in the frame"), nil)
        }
        return (print, uiText("Giữ yên khuôn mặt", "Hold still"), FaceAngles(yaw: yaw * 180 / .pi, pitch: pitch * 180 / .pi))
    }

    private func eye(_ region: VNFaceLandmarkRegion2D?, _ face: VNFaceObservation, _ extent: CGRect) -> CGPoint? {
        guard let points = region?.normalizedPoints, !points.isEmpty else { return nil }
        let box = face.boundingBox
        let x = points.reduce(CGFloat.zero) { $0 + $1.x } / CGFloat(points.count)
        let y = points.reduce(CGFloat.zero) { $0 + $1.y } / CGFloat(points.count)
        return CGPoint(x: extent.minX + (box.minX + x*box.width)*extent.width,
                       y: extent.minY + (box.minY + y*box.height)*extent.height)
    }

    private func descriptor(_ image: CIImage, _ first: CGPoint, _ second: CGPoint, compact: Bool) -> FacePrint? {
        let (left, right) = first.x < second.x ? (first, second) : (second, first)
        let dx = right.x - left.x, dy = right.y - left.y
        let separation = hypot(dx, dy)
        guard abs(dy) < dx * 0.5 else { return nil }
        let transform = CGAffineTransform(translationX: 23, y: 46)
            .rotated(by: -atan2(dy, dx)).scaledBy(x: 26/separation, y: 26/separation)
            .translatedBy(x: -left.x, y: -left.y)
        let n = FacePrint.side
        let rect = CGRect(x: 0, y: 0, width: n, height: n)
        let aligned = image.transformed(by: transform)
        var pixels = [UInt8](repeating: 0, count: n*n)
        pixels.withUnsafeMutableBytes {
            Self.renderContext.render(aligned, toBitmap: $0.baseAddress!, rowBytes: n, bounds: rect,
                           format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        }
        return FacePrint(pixels: pixels, compact: compact)
    }
}
