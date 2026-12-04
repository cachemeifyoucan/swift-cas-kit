/// The value of a `String` field, read without creating a `String`.
///
/// Generated as `$name` for every `String` property of a node or SubNode type.
/// For an encoded value it points at the stored UTF-8; for a SubNode that
/// isn't encoded yet it wraps the `String` it holds.
public struct CASStringView: Sendable, Hashable, CustomStringConvertible {
    @usableFromInline
    enum Storage: Sendable {
        case encoded(CASFieldDecoder)
        case string(String)
    }

    @usableFromInline let storage: Storage

    @inlinable
    public init(encoded decoder: CASFieldDecoder) {
        storage = .encoded(decoder)
    }

    @inlinable
    public init(_ string: String) {
        storage = .string(string)
    }

    /// The number of UTF-8 code units.
    @inlinable
    public var utf8Count: Int {
        switch storage {
        case .encoded(let decoder): decoder.bytes.count
        case .string(let string): string.utf8.count
        }
    }

    /// Whether the string is empty.
    @inlinable
    public var isEmpty: Bool { utf8Count == 0 }

    /// Calls `body` with the UTF-8 code units, without copying them.
    @inlinable
    public func withUTF8<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        switch storage {
        case .encoded(let decoder):
            return try withExtendedLifetime(decoder) {
                try decoder.bytes.withMemoryRebound(to: UInt8.self, body)
            }
        case .string(var string):
            return try string.withUTF8(body)
        }
    }

    /// The value as a `String`.
    public var string: String {
        switch storage {
        case .encoded(let decoder): String(decoding: decoder.bytes, as: UTF8.self)
        case .string(let string): string
        }
    }

    public var description: String { string }

    public static func == (lhs: CASStringView, rhs: CASStringView) -> Bool {
        lhs.withUTF8 { lhs in rhs.withUTF8 { rhs in lhs.elementsEqual(rhs) } }
    }

    public static func == (lhs: CASStringView, rhs: String) -> Bool {
        var rhs = rhs
        return lhs.withUTF8 { lhs in rhs.withUTF8 { rhs in lhs.elementsEqual(rhs) } }
    }

    public static func == (lhs: String, rhs: CASStringView) -> Bool {
        rhs == lhs
    }

    public func hash(into hasher: inout Hasher) {
        withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}
