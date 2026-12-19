import Foundation

/// Decides when a room is too dark for the camera. Latches on for the rest of
/// the scan: once lit, the room measures bright and would otherwise flicker.
public struct EdgeLightDecider: Sendable {
    /// Cameras start dark while auto-exposure settles.
    static let warmUp: TimeInterval = 0.7
    static let interval: TimeInterval = 0.15
    static let requiredDarkSamples = 3

    public let threshold: Double
    public private(set) var isOn = false
    private let startedAt: TimeInterval
    private var lastSample: TimeInterval?
    private var darkSamples = 0

    public init(startedAt: TimeInterval, threshold: Double = 0.14) {
        self.startedAt = startedAt
        self.threshold = threshold
    }

    /// Returns true once, at the moment the light should turn on.
    public mutating func observe(luma: Double, at now: TimeInterval) -> Bool {
        guard !isOn, now - startedAt >= Self.warmUp else { return false }
        if let lastSample, now - lastSample < Self.interval { return false }
        lastSample = now
        darkSamples = luma < threshold ? darkSamples + 1 : 0
        isOn = darkSamples >= Self.requiredDarkSamples
        return isOn
    }
}
