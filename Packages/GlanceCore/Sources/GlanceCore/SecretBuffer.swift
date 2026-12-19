import Foundation

/// Plaintext password storage that can actually be erased.
///
/// The bytes live in one heap block that is locked out of swap and overwritten
/// before release. Swift can't promise more: the secure text field hands us a
/// `String` we don't control, `CGEvent` copies the characters it carries, and
/// CryptoKit returns one `Data` that we wipe ourselves. Those copies are kept as
/// few and as short-lived as the APIs allow.
public final class SecretBuffer: @unchecked Sendable {
    private let storage: UnsafeMutableRawBufferPointer

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public init(count: Int) {
        storage = .allocate(byteCount: count, alignment: 16)
        if let base = storage.baseAddress, count > 0 {
            memset(base, 0, count)
            mlock(base, count)
        }
    }

    /// Copies the bytes and then wipes the source.
    public convenience init(consuming data: inout Data) {
        self.init(count: data.count)
        data.withUnsafeBytes { storage.copyMemory(from: $0) }
        data.withUnsafeMutableBytes { if let base = $0.baseAddress { _ = memset_s(base, $0.count, 0, $0.count) } }
        data = Data()
    }

    /// For text-field input. The `String` itself can't be wiped; drop it immediately.
    public convenience init(utf8 string: String) {
        let utf8 = string.utf8
        self.init(count: utf8.count)
        storage.copyBytes(from: utf8)
    }

    deinit {
        wipe()
        if let base = storage.baseAddress, count > 0 { munlock(base, count) }
        storage.deallocate()
    }

    public func wipe() {
        if let base = storage.baseAddress, count > 0 { _ = memset_s(base, count, 0, count) }
    }

    public func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(storage))
    }

    func withMutableBytes<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R {
        try body(storage)
    }
}

/// A password decoded to UTF-16 and cut into batches small enough for keyboard
/// events. Uses Unicode text rather than key codes, so any character on any
/// keyboard layout types correctly. Never builds a `String`.
public final class SecretKeystrokes: @unchecked Sendable {
    /// Longer payloads are silently truncated by the event system.
    public static let maximumBatch = 20

    private let units: SecretBuffer
    public let batches: [Range<Int>]

    /// `nil` when the bytes aren't valid UTF-8 or contain control characters
    /// (a newline would submit the field early).
    public init?(_ password: SecretBuffer) {
        // UTF-16 never needs more units than UTF-8 needs bytes.
        let buffer = SecretBuffer(count: password.count * 2)
        let length: Int? = password.withBytes { bytes in
            buffer.withMutableBytes { raw in
                let out = raw.bindMemory(to: UInt16.self)
                var decoder = UTF8(), iterator = bytes.makeIterator(), used = 0
                while true {
                    switch decoder.decode(&iterator) {
                    case .scalarValue(let scalar):
                        guard scalar.value >= 0x20, scalar.value != 0x7F else { return nil }
                        for unit in UTF16.encode(scalar)! {
                            out[used] = unit
                            used += 1
                        }
                    case .emptyInput: return used
                    case .error: return nil
                    }
                }
            }
        }
        guard let length, length > 0 else { return nil }
        units = buffer
        batches = buffer.withBytes { raw in
            let text = raw.bindMemory(to: UInt16.self)
            var ranges: [Range<Int>] = [], start = 0
            while start < length {
                var end = min(start + Self.maximumBatch, length)
                // Never split a surrogate pair across two events.
                if end < length, UTF16.isLeadSurrogate(text[end - 1]) { end -= 1 }
                ranges.append(start..<end)
                start = end
            }
            return ranges
        }
    }

    public func withBatch<R>(_ range: Range<Int>, _ body: (UnsafePointer<UInt16>, Int) throws -> R) rethrows -> R? {
        try units.withBytes { raw in
            let text = raw.bindMemory(to: UInt16.self)
            guard let base = text.baseAddress, range.upperBound <= text.count else { return nil }
            return try body(base + range.lowerBound, range.count)
        }
    }

    public func wipe() { units.wipe() }
}
