import CoreImage
import CoreML
import Vision

public enum FaceFrameResult: Sendable {
    case noFace, multipleFaces, adjustPosition
    case embedding([Float], yaw: Double?)
}

/// Own on the capture queue. Inputs are upright, unmirrored camera buffers.
public final class FaceMatcher {
    enum Failure: Error { case missingModel, invalidModel, bufferAllocation }
    private let model: MLModel
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    public init(modelURL: URL? = nil) throws {
        let bundled = Bundle.main.url(forResource: "FaceEmbedding", withExtension: "mlmodelc", subdirectory: "Face")
        guard let url = modelURL ?? bundled else { throw Failure.missingModel }
        model = try MLModel(contentsOf: url)
        guard let size = model.modelDescription.inputDescriptionsByName["data"]?.imageConstraint,
              size.pixelsWide == 112, size.pixelsHigh == 112,
              model.modelDescription.outputDescriptionsByName["embedding"]?.multiArrayConstraint?.shape == [1, 128]
        else { throw Failure.invalidModel }
    }

    public func analyze(_ pixels: CVPixelBuffer) throws -> FaceFrameResult {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up)
        let rectangles = VNDetectFaceRectanglesRequest()
        let landmarks = VNDetectFaceLandmarksRequest()
        try handler.perform([landmarks, rectangles])
        let boxes = rectangles.results ?? []
        let faces = landmarks.results ?? []
        // Count everyone Vision locates, even if landmarks on a second face would be unreadable.
        guard faces.count <= 1, boxes.count <= 1 else { return .multipleFaces }
        guard let face = faces.first else { return boxes.isEmpty ? .noFace : .adjustPosition }
        if let other = boxes.first, !face.boundingBox.intersects(other.boundingBox) { return .multipleFaces }
        let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        let box = VNImageRectForNormalizedRect(face.boundingBox, Int(size.width), Int(size.height))
        guard min(box.width, box.height) >= 80,
              CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2).contains(box),
              abs(face.yaw?.doubleValue ?? 0) <= 0.85, abs(face.pitch?.doubleValue ?? 0) <= 0.52,
              let points = face.landmarks, let transform = Self.alignment(points, imageSize: size)
        else { return .adjustPosition }
        let quality = VNDetectFaceCaptureQualityRequest()
        quality.inputFaceObservations = [face]
        try handler.perform([quality])
        guard let score = quality.results?.first?.faceCaptureQuality, score >= 0.15
        else { return .adjustPosition }

        let aligned = CIImage(cvPixelBuffer: pixels).transformed(by: transform)
        var output: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 112, 112, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &output)
        guard status == kCVReturnSuccess, let output else { throw Failure.bufferAllocation }
        context.render(aligned, to: output, bounds: CGRect(x: 0, y: 0, width: 112, height: 112), colorSpace: colorSpace)
        return .embedding(try embedding(aligned: output), yaw: face.yaw?.doubleValue)
    }

    func embedding(aligned buffer: CVPixelBuffer) throws -> [Float] {
        let input = try MLDictionaryFeatureProvider(dictionary: ["data": MLFeatureValue(pixelBuffer: buffer)])
        let result = try model.prediction(from: input)
        guard let values = result.featureValue(for: "embedding")?.multiArrayValue, values.count == 128
        else { throw Failure.invalidModel }
        let vector = (0..<values.count).map { values[$0].floatValue }
        guard vector.allSatisfy(\.isFinite) else { throw Failure.invalidModel }
        return vector
    }

    private static func alignment(_ landmarks: VNFaceLandmarks2D, imageSize: CGSize) -> CGAffineTransform? {
        func center(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let region, region.pointCount > 0 else { return nil }
            return average(region.pointsInImage(imageSize: imageSize))
        }
        guard let eyeA = center(landmarks.leftEye), let eyeB = center(landmarks.rightEye),
              let nose = center(landmarks.nose), let lips = landmarks.outerLips?.pointsInImage(imageSize: imageSize),
              let left = lips.min(by: { $0.x < $1.x }), let right = lips.max(by: { $0.x < $1.x })
        else { return nil }
        let eyes = [eyeA, eyeB].sorted { $0.x < $1.x }
        return alignmentTransform(for: eyes + [nose, left, right])
    }

    // SFace's template is published in top-left image coordinates. Vision and Core Image use bottom-left.
    static let template = [
        CGPoint(x: 38.2946, y: 112 - 51.6963), CGPoint(x: 73.5318, y: 112 - 51.5014),
        CGPoint(x: 56.0252, y: 112 - 71.7366), CGPoint(x: 41.5493, y: 112 - 92.3655),
        CGPoint(x: 70.7299, y: 112 - 92.2041)
    ]

    private static func average(_ points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    /// Least-squares fit of translation, rotation and uniform scale across all five anchors.
    static func alignmentTransform(for points: [CGPoint]) -> CGAffineTransform? {
        guard points.count == template.count else { return nil }
        let from = average(points), to = average(template)
        var dot = CGFloat.zero, cross = CGFloat.zero, energy = CGFloat.zero
        for (p, q) in zip(points, template) {
            let x = p.x - from.x, y = p.y - from.y
            let u = q.x - to.x, v = q.y - to.y
            energy += x * x + y * y
            dot += x * u + y * v
            cross += x * v - y * u
        }
        guard energy.isFinite, energy > 1, dot.isFinite, cross.isFinite else { return nil }
        let a = dot / energy, b = cross / energy
        guard a * a + b * b > 0.000001 else { return nil }
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: to.x - a * from.x + b * from.y, ty: to.y - b * from.x - a * from.y)
    }
}
