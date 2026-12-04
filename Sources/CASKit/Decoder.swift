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

/// What a ``CASFieldDecoder`` reads from, and keeps alive: a loaded node
/// object, or the fragment of a detached SubNode.
///
/// A class, so that copying a value or a decoder is a single retain.
@usableFromInline
class CASRecordOwner: @unchecked Sendable {
    /// The record ref at `index`.
    @usableFromInline
    func refEntry(at index: Int) -> CASRefEntry {
        fatalError("abstract")
    }
}

/// A loaded node object. Its ref 0 is the schema; record refs start at 1.
@usableFromInline
final class CASObjectOwner: CASRecordOwner, @unchecked Sendable {
    @usableFromInline let object: CASObject

    @usableFromInline
    init(_ object: CASObject) {
        self.object = object
    }

    @usableFromInline
    override func refEntry(at index: Int) -> CASRefEntry {
        CASRefEntry(store: object.store, ref: object.ref(at: index + 1))
    }
}

/// The encoding of a SubNode value that isn't inside a stored object (yet):
/// its record bytes and the nodes it references.
@usableFromInline
final class CASFragment: CASRecordOwner, @unchecked Sendable {
    @usableFromInline let bytes: UnsafeMutableRawBufferPointer
    @usableFromInline let refs: [CASRefEntry]

    @usableFromInline
    init(bytes source: [UInt8], refs: [CASRefEntry]) {
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: source.count, alignment: 1)
        source.withUnsafeBytes { bytes.copyMemory(from: $0) }
        self.bytes = bytes
        self.refs = refs
    }

    deinit {
        bytes.deallocate()
    }

    @usableFromInline
    override func refEntry(at index: Int) -> CASRefEntry {
        refs[index]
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

    @inlinable
    init(owner: CASRecordOwner, bytes: UnsafeRawBufferPointer, refBase: Int, refCount: Int) {
        self.owner = owner
        self.bytes = bytes
        self.refBase = refBase
        self.refCount = refCount
    }

    /// The value's `index`th ref.
    @inlinable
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
    @inlinable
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

    @inlinable
    func u32(at offset: Int) -> Int {
        Int(load(UInt32.self, at: offset))
    }

    /// The byte and ref ranges of a record's field, relative to the record.
    @inlinable
    func fieldRanges(_ index: Int, of layout: CASRecordLayout) -> (bytes: Range<Int>, refs: Range<Int>) {
        let field = layout.placements[index]
        let byteRange: Range<Int>
        if field.fixedSize >= 0 {
            byteRange = field.fixedOffset..<(field.fixedOffset + field.fixedSize)
        } else {
            let start = field.previousByteEndOffset >= 0 ? u32(at: field.previousByteEndOffset) : layout.fixedSize
            byteRange = start..<u32(at: field.byteEndOffset)
        }
        let refStart = (field.refAnchorOffset >= 0 ? u32(at: field.refAnchorOffset) : 0) + field.refDelta
        let refEnd = field.fixedRefs >= 0 ? refStart + field.fixedRefs : u32(at: field.refEndOffset)
        return (byteRange, refStart..<refEnd)
    }

    /// The decoder of a record's field.
    @inlinable
    func field(_ index: Int, of layout: CASRecordLayout) -> CASFieldDecoder {
        let ranges = fieldRanges(index, of: layout)
        return slice(bytes: ranges.bytes, refs: ranges.refs)
    }

    /// Reads a record's field.
    @inlinable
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
