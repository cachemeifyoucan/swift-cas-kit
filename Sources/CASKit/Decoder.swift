import CASCore

/// A reference from a record to a node: the node's object in some store.
public struct CASRefEntry: @unchecked Sendable {
    public let store: CASStore
    public let ref: ObjectRef

    public init(store: CASStore, ref: ObjectRef) {
        self.store = store
        self.ref = ref
    }
}

/// The encoding of a SubNode value that isn't inside a stored object (yet):
/// its record bytes and the nodes it references.
public final class CASFragment: @unchecked Sendable {
    let bytes: UnsafeMutableRawBufferPointer
    let refs: [CASRefEntry]

    init(bytes source: [UInt8], refs: [CASRefEntry]) {
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: source.count, alignment: 1)
        source.withUnsafeBytes { bytes.copyMemory(from: $0) }
        self.bytes = bytes
        self.refs = refs
    }

    deinit {
        bytes.deallocate()
    }
}

/// What a ``CASFieldDecoder`` reads from, and keeps alive.
@usableFromInline
enum CASRecordOwner: @unchecked Sendable {
    /// A node object. Its ref 0 is the schema; record refs start at 1.
    case object(CASObject)
    /// A detached SubNode.
    case fragment(CASFragment)

    func refEntry(at index: Int) -> CASRefEntry {
        switch self {
        case .object(let object):
            CASRefEntry(store: object.store, ref: object.ref(at: index + 1))
        case .fragment(let fragment):
            fragment.refs[index]
        }
    }
}

/// A view of one encoded value: its bytes, and the refs it owns.
///
/// Decoders don't copy: they point into a stored object or a fragment, which
/// the decoder keeps alive.
public struct CASFieldDecoder: @unchecked Sendable {
    @usableFromInline let owner: CASRecordOwner
    /// The value's bytes.
    public let bytes: UnsafeRawBufferPointer
    @usableFromInline let refBase: Int
    /// The number of refs the value owns.
    public let refCount: Int

    @usableFromInline
    init(owner: CASRecordOwner, bytes: UnsafeRawBufferPointer, refBase: Int, refCount: Int) {
        self.owner = owner
        self.bytes = bytes
        self.refBase = refBase
        self.refCount = refCount
    }

    /// The value's `index`th ref.
    public func refEntry(at index: Int) -> CASRefEntry {
        precondition(index >= 0 && index < refCount, "ref index out of range")
        return owner.refEntry(at: refBase + index)
    }

    /// Loads the node at ref `index`. Traps if the store doesn't have it;
    /// validated values always do.
    public func node(at index: Int) -> CASNodeStorage {
        let entry = refEntry(at: index)
        do {
            if let object = try entry.store.load(entry.ref) {
                return CASNodeStorage(object: object)
            }
            fatalError("CASKit: object \(entry.store.id(of: entry.ref)) is missing from its store")
        } catch {
            fatalError("CASKit: failed to load object \(entry.store.id(of: entry.ref)): \(error)")
        }
    }

    /// Loads the node at ref `index`, reporting a missing object as an error.
    func loadNode(at index: Int) throws(CASKitError) -> CASNodeStorage {
        let entry = refEntry(at: index)
        let object: CASObject?
        do {
            object = try entry.store.load(entry.ref)
        } catch {
            throw .cas(error)
        }
        guard let object else {
            throw .contentMissing(entry.store.id(of: entry.ref))
        }
        return CASNodeStorage(object: object)
    }

    /// A decoder for part of this value.
    public func slice(bytes byteRange: Range<Int>, refs refRange: Range<Int>) -> CASFieldDecoder {
        CASFieldDecoder(
            owner: owner,
            bytes: UnsafeRawBufferPointer(rebasing: bytes[byteRange]),
            refBase: refBase + refRange.lowerBound,
            refCount: refRange.count
        )
    }

    /// Reads a little-endian integer at `offset`.
    @inlinable
    public func load<T: FixedWidthInteger>(_ type: T.Type, at offset: Int = 0) -> T {
        T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
    }

    func u32(at offset: Int) -> Int {
        Int(load(UInt32.self, at: offset))
    }

    /// The byte and ref ranges of a record's field, relative to the record.
    func fieldRanges(_ index: Int, of layout: CASRecordLayout) -> (bytes: Range<Int>, refs: Range<Int>) {
        let field = layout.fields[index]
        let byteRange: Range<Int>
        switch field.layout.bytes {
        case .fixed(let size):
            byteRange = field.fixedOffset..<(field.fixedOffset + size)
        case .variable:
            let start = field.previousByteEndOffset.map { u32(at: $0) } ?? layout.fixedSize
            byteRange = start..<u32(at: field.byteEndOffset)
        }
        let refStart = (field.refAnchorOffset.map { u32(at: $0) } ?? 0) + field.refDelta
        let refRange: Range<Int>
        switch field.layout.refs {
        case .fixed(let count):
            refRange = refStart..<(refStart + count)
        case .variable:
            refRange = refStart..<u32(at: field.refEndOffset)
        }
        return (byteRange, refRange)
    }

    /// The decoder of a record's field.
    func field(_ index: Int, of layout: CASRecordLayout) -> CASFieldDecoder {
        let ranges = fieldRanges(index, of: layout)
        return slice(bytes: ranges.bytes, refs: ranges.refs)
    }

    /// Reads a record's field.
    func read<F: CASField>(_ index: Int, of layout: CASRecordLayout) -> F {
        F.casDecode(field(index, of: layout))
    }

    /// Whether two values have the same encoding. Refs are compared by
    /// object: by ref within a store, by ID across stores.
    func hasSameEncoding(as other: CASFieldDecoder) -> Bool {
        guard bytes.count == other.bytes.count, refCount == other.refCount else { return false }
        guard bytes.elementsEqual(other.bytes) else { return false }
        for index in 0..<refCount {
            let lhs = refEntry(at: index)
            let rhs = other.refEntry(at: index)
            if lhs.store === rhs.store {
                if lhs.ref != rhs.ref { return false }
            } else if lhs.store.id(of: lhs.ref) != rhs.store.id(of: rhs.ref) {
                return false
            }
        }
        return true
    }

    func hashEncoding(into hasher: inout Hasher) {
        hasher.combine(bytes.count)
        hasher.combine(bytes: bytes)
        for index in 0..<refCount {
            let entry = refEntry(at: index)
            hasher.combine(entry.store.id(of: entry.ref))
        }
    }
}
