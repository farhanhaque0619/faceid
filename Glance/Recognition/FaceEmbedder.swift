import CoreML
import CoreVideo
import GlanceCore

/// Turns an aligned face into a 512-number embedding. Swap the model by writing
/// another type that conforms to this; `modelID` keeps old enrollments from
/// being compared with vectors from a different model.
nonisolated protocol FaceEmbedder: Sendable {
    var modelID: String { get }
    func embedding(for face: AlignedFace) throws -> Embedding
}

nonisolated enum EmbedderError: LocalizedError {
    case modelMissing, badOutput

    var errorDescription: String? {
        switch self {
        case .modelMissing: "The face recognition model is missing from the app. Reinstall Glance."
        case .badOutput: "The face recognition model returned something unexpected."
        }
    }
}

/// InsightFace MobileFaceNet trained on WebFace600K (`w600k_mbf`). Input is a
/// 112x112 RGB image; scaling to -1...1 is built into the converted model.
nonisolated final class ArcFaceEmbedder: FaceEmbedder, @unchecked Sendable {
    static let currentModelID = "arcface-w600k_mbf-v1"
    var modelID: String { Self.currentModelID }
    private let model: MLModel

    /// Takes about a tenth of a second, so load once, off the main actor.
    init(contentsOf url: URL? = Bundle.main.url(forResource: "ArcFace", withExtension: "mlmodelc")) throws {
        guard let url else { throw EmbedderError.modelMissing }
        let configuration = MLModelConfiguration()
        let hasNeuralEngine = MLModel.availableComputeDevices.contains {
            if case .neuralEngine = $0 { true } else { false }
        }
        // Keeping inference off the GPU leaves it free to hold 120 Hz for the notch
        // animation that runs at the same time (an idea from the reference implementation).
        configuration.computeUnits = hasNeuralEngine ? .cpuAndNeuralEngine : .all
        model = try MLModel(contentsOf: url, configuration: configuration)
    }

    func embedding(for face: AlignedFace) throws -> Embedding {
        let input = try MLDictionaryFeatureProvider(dictionary: ["input_image": MLFeatureValue(pixelBuffer: face.pixels)])
        guard let output = try model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue,
              let embedding = Embedding(raw: Array(MLShapedArray<Float>(converting: output).scalars)) else {
            throw EmbedderError.badOutput
        }
        return embedding
    }
}
