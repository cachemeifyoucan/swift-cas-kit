import CCASCore

/// The hash function and object encoding a store uses to compute IDs.
///
/// IDs are only comparable within one schema. Both builtin stores (in-memory
/// and on-disk) use ``builtin``; a plugin store reports its own.
public struct CASHashSchema: Hashable, Sendable, CustomStringConvertible {
    /// The schema identifier, as reported by the store.
    public let identifier: String

    public init(identifier: String) {
        self.identifier = identifier
    }

    /// The schema of the builtin stores: BLAKE3, with 32-byte digests.
    public static let builtin = CASHashSchema(identifier: CASCORE_BUILTIN_HASH_SCHEMA)

    public var description: String { identifier }
}

/// The identity of a CAS object: a digest of its data and of the IDs of the
/// objects it references, in some ``CASHashSchema``.
///
/// A `CASID` doesn't belong to a store. Within a schema, the same content has
/// the same ID in every store: the builtin in-memory store, any builtin
/// on-disk store, and ``hashBuiltinObject(data:refs:)``, which computes it
/// without storing anything.
public struct CASID: Hashable, Sendable {
    /// The schema the digest belongs to.
    public let schema: CASHashSchema
    private let storage: Storage

    /// The largest digest a store may use, in bytes.
    public static let maxByteCount = Int(CASCORE_MAX_DIGEST_SIZE)

    private enum Storage: Hashable, Sendable {
        /// Digests of builtin size are kept inline, so builtin IDs never
        /// allocate. Every 32-byte digest uses this case, whatever its schema,
        /// so equal digests always compare equal.
        case inline(InlineDigest)
        case bytes([UInt8])
    }

    private struct InlineDigest: Hashable, Sendable, BitwiseCopyable {
        var w0: UInt64 = 0, w1: UInt64 = 0, w2: UInt64 = 0, w3: UInt64 = 0
        static let byteCount = Int(CASCORE_BUILTIN_DIGEST_SIZE)
    }

    /// Creates an ID from its digest bytes.
    ///
    /// - Precondition: `bytes` has at most ``maxByteCount`` elements.
    public init(schema: CASHashSchema, bytes: some Collection<UInt8>) {
        precondition(bytes.count <= Self.maxByteCount, "a digest has at most \(Self.maxByteCount) bytes")
        self.schema = schema
        if bytes.count == InlineDigest.byteCount {
            var digest = InlineDigest()
            withUnsafeMutableBytes(of: &digest) { _ = $0.initializeMemory(as: UInt8.self, from: bytes) }
            self.storage = .inline(digest)
        } else {
            self.storage = .bytes(Array(bytes))
        }
    }

    init(schema: CASHashSchema, _ digest: cascore_digest_t) {
        var digest = digest
        let count = digest.size
        self = Swift.withUnsafeBytes(of: &digest.bytes) { buffer in
            CASID(schema: schema, bytes: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
    }

    var digest: cascore_digest_t {
        var digest = cascore_digest_t()
        withUnsafeBytes { bytes in
            Swift.withUnsafeMutableBytes(of: &digest.bytes) { $0.copyMemory(from: bytes) }
            digest.size = bytes.count
        }
        return digest
    }

    /// The number of bytes in the digest.
    public var byteCount: Int {
        switch storage {
        case .inline: InlineDigest.byteCount
        case .bytes(let bytes): bytes.count
        }
    }

    /// The digest bytes.
    public var bytes: [UInt8] {
        withUnsafeBytes { Array($0) }
    }

    /// Calls `body` with the digest bytes.
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        switch storage {
        case .inline(let digest):
            return try Swift.withUnsafeBytes(of: digest, body)
        case .bytes(let bytes):
            return try bytes.withUnsafeBytes(body)
        }
    }

    // MARK: Builtin schema

    /// The ID an object with `data` and references to `refs` has in the
    /// builtin schema, computed without storing it.
    ///
    /// - Precondition: every element of `refs` is a builtin ID.
    public static func hashBuiltinObject(data: UnsafeRawBufferPointer, refs: [CASID]) -> CASID {
        precondition(refs.allSatisfy { $0.schema == .builtin }, "refs must be builtin IDs")
        let digests = refs.map(\.digest)
        return digests.withUnsafeBufferPointer { digests in
            CASID(
                schema: .builtin,
                cascore_builtin_hash_object(cascore_data_t(data), digests.baseAddress, digests.count)
            )
        }
    }

    /// The ID an object with `data` and references to `refs` has in the
    /// builtin schema, computed without storing it.
    ///
    /// - Precondition: every element of `refs` is a builtin ID.
    public static func hashBuiltinObject(data: some Sequence<UInt8>, refs: [CASID] = []) -> CASID {
        withContiguousBytes(data) { hashBuiltinObject(data: $0, refs: refs) }
    }

    /// Parses a builtin ID printed as `llvmcas://<hex>`. IDs of other schemas
    /// are parsed by their store, with ``CASStore/parseID(_:)``.
    public init(parsingBuiltin printed: String) throws(CASError) {
        let prefix = "llvmcas://"
        guard printed.hasPrefix(prefix) else {
            throw CASError("'\(printed)' is not a builtin CAS ID: missing '\(prefix)'")
        }
        let hex = Array(printed.utf8.dropFirst(prefix.utf8.count))
        guard hex.count == 2 * InlineDigest.byteCount else {
            throw CASError("'\(printed)' is not a builtin CAS ID: expected \(2 * InlineDigest.byteCount) hex digits")
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(InlineDigest.byteCount)
        for i in stride(from: 0, to: hex.count, by: 2) {
            guard let high = hexValue(hex[i]), let low = hexValue(hex[i + 1]) else {
                throw CASError("'\(printed)' is not a builtin CAS ID: invalid hex digit")
            }
            bytes.append(high << 4 | low)
        }
        self.init(schema: .builtin, bytes: bytes)
    }
}

extension CASID: CustomStringConvertible {
    /// For a builtin ID, its printed form `llvmcas://<hex>`; for another
    /// schema, `<schema>:<hex>`. ``CASStore/printID(_:)`` gives the form a
    /// store itself uses.
    public var description: String {
        let hex = withUnsafeBytes { hexString($0) }
        return schema == .builtin ? "llvmcas://" + hex : "\(schema):\(hex)"
    }
}

extension CASID: CustomDebugStringConvertible {
    public var debugDescription: String { "CASID(\(description))" }
}

/// The BLAKE3 hash function, as used by the builtin stores.
public enum BLAKE3 {
    /// The size of a BLAKE3 hash, in bytes.
    public static let byteCount = Int(CASCORE_BUILTIN_DIGEST_SIZE)

    /// The plain BLAKE3 hash of `data`.
    public static func hash(_ data: UnsafeRawBufferPointer) -> [UInt8] {
        CASID(schema: .builtin, cascore_blake3(cascore_data_t(data))).bytes
    }

    /// The plain BLAKE3 hash of `data`.
    public static func hash(_ data: some Sequence<UInt8>) -> [UInt8] {
        withContiguousBytes(data) { hash($0) }
    }
}

// MARK: Helpers

extension cascore_data_t {
    init(_ buffer: UnsafeRawBufferPointer) {
        self.init(data: buffer.baseAddress, size: buffer.count)
    }
}

private func hexValue(_ c: UInt8) -> UInt8? {
    switch c {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
    default: nil
    }
}

private func hexString(_ bytes: UnsafeRawBufferPointer) -> String {
    let digits = Array("0123456789abcdef".utf8)
    return String(unsafeUninitializedCapacity: bytes.count * 2) { buffer in
        for (i, byte) in bytes.enumerated() {
            buffer[2 * i] = digits[Int(byte >> 4)]
            buffer[2 * i + 1] = digits[Int(byte & 0xf)]
        }
        return bytes.count * 2
    }
}

/// Calls `body` with the bytes of `data`, copying them only if the sequence
/// has no contiguous storage.
func withContiguousBytes<R, E: Error>(
    _ data: some Sequence<UInt8>,
    _ body: (UnsafeRawBufferPointer) throws(E) -> R
) throws(E) -> R {
    // The standard library helpers are `rethrows`, which erases the error
    // type; carry it through a `Result` instead.
    if let result = data.withContiguousStorageIfAvailable({ buffer in
        Result { () throws(E) -> R in try body(UnsafeRawBufferPointer(buffer)) }
    }) {
        return try result.get()
    }
    return try Array(data).withUnsafeBytes { buffer in
        Result { () throws(E) -> R in try body(buffer) }
    }.get()
}
