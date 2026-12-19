import Foundation
import Testing
@testable import GlanceCore

@Suite struct MatchingTests {
    @Test func embeddingsAreUnitLength() {
        let e = Make.embedding(1)
        #expect(abs(e.similarity(to: e) - 1) < 1e-5)
        #expect(abs(e.values.reduce(0) { $0 + $1 * $1 } - 1) < 1e-4)
    }

    @Test func invalidVectorsAreRejected() {
        #expect(Embedding(raw: [Float](repeating: 0, count: 512)) == nil)
        #expect(Embedding(raw: [Float](repeating: .nan, count: 512)) == nil)
        #expect(Embedding(raw: [Float](repeating: .infinity, count: 512)) == nil)
        #expect(Embedding(raw: [1, 2, 3]) == nil)
    }

    @Test func similarityIsScaleInvariant() {
        let raw = Make.embedding(2).values
        let scaled = Embedding(raw: raw.map { $0 * 37 })!
        #expect(abs(scaled.similarity(to: Make.embedding(2)) - 1) < 1e-5)
    }

    @Test func mismatchedSizesNeverMatch() {
        let short = Embedding(raw: [1, 0], expectedDimension: 2)!
        #expect(short.similarity(to: Make.embedding(1)) == -1)
    }

    @Test(arguments: [0.2, 0.5, 0.9] as [Float])
    func helperProducesRequestedCosine(_ cosine: Float) {
        let base = Make.embedding(3)
        #expect(abs(Make.embedding(near: base, cosine: cosine).similarity(to: base) - cosine) < 1e-3)
    }

    @Test func embeddingSurvivesEncoding() throws {
        let e = Make.embedding(4)
        let back = try JSONDecoder().decode([Embedding].self, from: JSONEncoder().encode([e]))
        #expect(back[0].similarity(to: e) > 0.99999)
    }

    @Test func samePersonScoresAboveStranger() throws {
        let base = Make.embedding(5)
        let prepared = try #require(PreparedIdentity(Make.identity(base), modelID: Make.model))
        let same = FaceMatcher.score(Make.embedding(near: base, cosine: 0.85), against: prepared)
        let stranger = FaceMatcher.score(Make.embedding(6), against: prepared)
        #expect(FaceMatcher.isMatch(same, threshold: 0.63))
        #expect(!FaceMatcher.isMatch(stranger, threshold: 0.63))
    }

    @Test func scoreUsesTheStricterOfBothMeasures() {
        let id = UUID()
        let oddSample = MatchScore(identityID: id, name: "", centroid: 0.3, nearestSamples: 0.95)
        let blurryCentroid = MatchScore(identityID: id, name: "", centroid: 0.95, nearestSamples: 0.3)
        #expect(!FaceMatcher.isMatch(oddSample, threshold: 0.6))
        #expect(!FaceMatcher.isMatch(blurryCentroid, threshold: 0.6))
    }

    @Test func oneLookalikeSampleIsNotEnough() throws {
        let owner = Make.embedding(7), stranger = Make.embedding(8)
        var identity = Make.identity(owner)
        identity.samples[0] = FaceSample(embedding: stranger, pose: .center, quality: 0.6)
        let prepared = try #require(PreparedIdentity(identity, modelID: Make.model))
        #expect(!FaceMatcher.isMatch(FaceMatcher.score(stranger, against: prepared), threshold: 0.63))
    }

    @Test func thresholdBoundary() {
        let id = UUID()
        #expect(FaceMatcher.isMatch(Make.score(0.63, id: id), threshold: 0.63))
        #expect(!FaceMatcher.isMatch(Make.score(0.6299, id: id), threshold: 0.63))
        #expect(!FaceMatcher.isMatch(nil, threshold: 0.63))
    }

    @Test func corruptThresholdCannotWeakenMatching() {
        let id = UUID()
        #expect(!FaceMatcher.isMatch(Make.score(0.2, id: id), threshold: 0))
        #expect(!FaceMatcher.isMatch(Make.score(0.2, id: id), threshold: -5))
        #expect(!FaceMatcher.isMatch(Make.score(0.9, id: id), threshold: .nan))
    }

    @Test func disabledEmptyOrForeignModelIdentitiesNeverTakePart() {
        let base = Make.embedding(9)
        #expect(PreparedIdentity(Make.identity(base, enabled: false), modelID: Make.model) == nil)
        #expect(PreparedIdentity(Make.identity(base, model: "other"), modelID: Make.model) == nil)
        #expect(PreparedIdentity(FaceIdentity(name: "x", samples: [], modelID: Make.model), modelID: Make.model) == nil)
    }

    @Test func bestPicksTheRightPerson() throws {
        let a = Make.embedding(10), b = Make.embedding(11)
        let people = [Make.identity(a, name: "A"), Make.identity(b, name: "B")].compactMap { PreparedIdentity($0, modelID: Make.model) }
        #expect(FaceMatcher.best(Make.embedding(near: b, cosine: 0.9), in: people)?.name == "B")
        #expect(FaceMatcher.best(a, in: []) == nil)
    }
}
