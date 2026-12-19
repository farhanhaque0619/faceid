import Accelerate
import Foundation

/// A unit-length face embedding. Construction is the only place normalization
/// happens, so every cosine similarity below is a plain dot product and a
/// malformed vector (zero, NaN, wrong size) can never enter the matcher.
public struct Embedding: Sendable, Equatable {
    public static let dimension = 512

    public let values: [Float]

    /// `nil` for anything that cannot be a real embedding. Callers treat `nil`
    /// as "no face", which can only ever fail to unlock.
    public init?(raw: [Float], expectedDimension: Int = Embedding.dimension) {
        guard raw.count == expectedDimension, raw.allSatisfy(\.isFinite) else { return nil }
        let norm = vDSP.sumOfSquares(raw).squareRoot()
        guard norm.isFinite, norm > 1e-6 else { return nil }
        values = vDSP.divide(raw, norm)
    }

    /// Cosine similarity in -1...1. Mismatched sizes score -1, the worst possible match.
    public func similarity(to other: Embedding) -> Float {
        guard values.count == other.values.count, !values.isEmpty else { return -1 }
        return min(1, max(-1, vDSP.dot(values, other.values)))
    }

    /// Renormalized mean direction of a set of embeddings.
    public static func centroid(of embeddings: [Embedding]) -> Embedding? {
        guard let first = embeddings.first else { return nil }
        var sum = [Float](repeating: 0, count: first.values.count)
        for embedding in embeddings {
            guard embedding.values.count == sum.count else { return nil }
            vDSP.add(sum, embedding.values, result: &sum)
        }
        return Embedding(raw: sum, expectedDimension: sum.count)
    }
}

extension Embedding: Codable {
    /// Stored as raw little-endian floats (2 KB) instead of a JSON number array (~10 KB).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let data = try container.decode(Data.self)
        guard data.count % 4 == 0 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Embedding has a partial float.")
        }
        let floats: [Float] = data.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map {
                Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
            }
        }
        guard let embedding = Embedding(raw: floats, expectedDimension: floats.count) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Embedding is not a valid vector.")
        }
        self = embedding
    }

    public func encode(to encoder: any Encoder) throws {
        var data = Data(capacity: values.count * 4)
        for value in values {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        var container = encoder.singleValueContainer()
        try container.encode(data)
    }
}
