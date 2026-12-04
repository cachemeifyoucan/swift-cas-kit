import CASCore

/// Builds the encoding of a record: a node or a SubNode.
///
/// Macro-generated initializers drive it: `beginRecord`, one `encodeField`
/// per field in declaration order, then `sealNode` or `finishSubNode`.
/// ``CASField`` implementations use the lower-level `append` and `write`
/// methods.
public struct CASRecordWriter {
    @usableFromInline var buffer: [UInt8] = []
    @usableFromInline var refs: [CASRefEntry] = []
    /// Where a fixed-size value being encoded writes its bytes.
    @usableFromInline var fixedSlot = 0
    /// The record being built, and the records it is nested in: a detached
    /// SubNode is encoded directly into the record that contains it.
    @usableFromInline var frame = Frame()
    @usableFromInline var outerFrames: [Frame] = []

    @usableFromInline
    struct Frame {
        @usableFromInline var layout: CASRecordLayout?
        @usableFromInline var start = 0
        @usableFromInline var refBase = 0
        @usableFromInline var nextField = 0

        @inlinable
        init() {}

        @inlinable
        init(layout: CASRecordLayout, start: Int, refBase: Int) {
            self.layout = layout
            self.start = start
            self.refBase = refBase
        }
    }

    @inlinable
    public init() {}

    /// The number of bytes written so far.
    @inlinable
    public var byteCount: Int { buffer.count }

    /// The number of refs written so far.
    @inlinable
    public var refCount: Int { refs.count }

    // MARK: Records

    /// Starts a record of type `layout`, nested in the current one if there
    /// is one.
    @inlinable
    public mutating func beginRecord(_ layout: CASRecordLayout) {
        if frame.layout != nil {
            outerFrames.append(frame)
        } else {
            buffer.reserveCapacity(layout.fixedSize + 64)
        }
        frame = Frame(layout: layout, start: buffer.count, refBase: refs.count)
        buffer.append(contentsOf: repeatElement(0, count: layout.fixedSize))
    }

    /// Encodes the current record's next field.
    @inlinable
    public mutating func encodeField<F: CASField>(_ value: F) {
        let field = frame.layout!.placements[frame.nextField]
        let refsBefore = refs.count
        if field.fixedSize >= 0 {
            fixedSlot = frame.start + field.fixedOffset
            value.casEncode(to: &self)
        } else {
            value.casEncode(to: &self)
            writeU32(buffer.count - frame.start, at: frame.start + field.byteEndOffset)
        }
        if field.fixedRefs >= 0 {
            precondition(refs.count - refsBefore == field.fixedRefs, "\(F.self) wrote the wrong number of refs")
        } else {
            writeU32(refs.count - frame.refBase, at: frame.start + field.refEndOffset)
        }
        frame.nextField += 1
    }

    /// Finishes the current record, returning to the one it is nested in.
    @inlinable
    public mutating func endRecord() {
        guard let layout = frame.layout else {
            preconditionFailure("no record was started")
        }
        precondition(frame.nextField == layout.fields.count, "not every field of \(layout.typeName) was encoded")
        frame = outerFrames.popLast() ?? Frame()
    }

    /// Finishes the record and stores it as the node object of type `type` in
    /// `store`.
    ///
    /// Referenced nodes that live in another store are imported first. Traps
    /// if the store fails, which only a persistent store can.
    public mutating func sealNode<T: CASRecord>(_ type: T.Type, in store: CASStore) -> CASNodeStorage {
        endRecord()
        precondition(outerFrames.isEmpty, "sealNode must finish the outermost record")
        do {
            let schema = try store.caskitState.schemaRef(for: T._casLayout, in: store)
            return try CASNodeStorage.store(record: buffer, refs: refs, schema: schema, in: store)
        } catch {
            fatalError("CASKit: failed to store \(T.self): \(error)")
        }
    }

    /// Finishes the record as a detached SubNode value.
    public mutating func finishSubNode() -> CASFieldDecoder {
        endRecord()
        precondition(outerFrames.isEmpty, "finishSubNode must finish the outermost record")
        let fragment = CASFragment(bytes: buffer, refs: refs)
        return CASFieldDecoder(
            owner: fragment,
            bytes: UnsafeRawBufferPointer(fragment.bytes),
            refBase: 0,
            refCount: refs.count
        )
    }

    // MARK: Primitives for CASField implementations

    /// Writes a fixed-size value's bytes at the current fixed slot, and moves
    /// the slot past them.
    @inlinable
    public mutating func writeFixed<T: FixedWidthInteger>(_ value: T) {
        let slot = fixedSlot
        buffer.withUnsafeMutableBytes { buffer in
            buffer.storeBytes(of: value.littleEndian, toByteOffset: slot, as: T.self)
        }
        fixedSlot += MemoryLayout<T>.size
    }

    /// Writes raw bytes at the current fixed slot, and moves the slot past them.
    @inlinable
    public mutating func writeFixed(bytes: UnsafeRawBufferPointer) {
        let slot = fixedSlot
        buffer.withUnsafeMutableBytes { buffer in
            UnsafeMutableRawBufferPointer(rebasing: buffer[slot..<(slot + bytes.count)]).copyMemory(from: bytes)
        }
        fixedSlot += bytes.count
    }

    /// Appends variable-size bytes.
    @inlinable
    public mutating func append(bytes: UnsafeRawBufferPointer) {
        buffer.append(contentsOf: bytes)
    }

    /// Appends variable-size bytes.
    @inlinable
    public mutating func append(bytes: some Sequence<UInt8>) {
        buffer.append(contentsOf: bytes)
    }

    /// Appends a little-endian integer.
    @inlinable
    public mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
    }

    /// Appends `count` zero bytes, and returns the offset of the first one.
    @inlinable
    public mutating func appendZeros(_ count: Int) -> Int {
        let offset = buffer.count
        buffer.append(contentsOf: repeatElement(0, count: count))
        return offset
    }

    /// Overwrites a u32 at `offset`.
    @inlinable
    public mutating func writeU32(_ value: Int, at offset: Int) {
        precondition(value >= 0 && value <= Int(UInt32.max), "record too large")
        buffer.withUnsafeMutableBytes { buffer in
            buffer.storeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian, toByteOffset: offset, as: UInt32.self)
        }
    }

    /// Appends a ref to a node.
    @inlinable
    public mutating func appendRef(_ entry: CASRefEntry) {
        refs.append(entry)
    }

    /// Encodes `value` as a standalone value, not as a record field: a
    /// fixed-size value gets fresh space, a variable-size one appends.
    @inlinable
    public mutating func encodeValue<F: CASField>(_ value: F) {
        if case .fixed(let size) = F.casLayout.bytes {
            fixedSlot = appendZeros(size)
        }
        value.casEncode(to: &self)
    }

    /// Copies an encoded value, bytes and refs.
    @inlinable
    public mutating func appendEncoding(of decoder: CASFieldDecoder) {
        buffer.append(contentsOf: decoder.bytes)
        for index in 0..<decoder.refCount {
            refs.append(decoder.refEntry(at: index))
        }
    }
}

extension CASRefEntry {
    /// The ref of this node in `store`, importing it if it lives elsewhere.
    func ref(in store: CASStore) throws(CASError) -> ObjectRef {
        if self.store === store {
            return ref
        }
        return try store.importObject(ref, from: self.store)
    }
}
