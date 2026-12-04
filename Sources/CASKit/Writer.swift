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
    /// The record being built. Records don't nest within a writer: a nested
    /// SubNode is encoded by its own writer and copied in.
    @usableFromInline var layout: CASRecordLayout?
    @usableFromInline var nextField = 0

    @inlinable
    public init() {}

    /// The number of bytes written so far.
    @inlinable
    public var byteCount: Int { buffer.count }

    /// The number of refs written so far.
    @inlinable
    public var refCount: Int { refs.count }

    // MARK: Records

    /// Starts a record of type `layout`.
    @inlinable
    public mutating func beginRecord(_ layout: CASRecordLayout) {
        precondition(self.layout == nil && buffer.isEmpty, "a writer builds one record")
        self.layout = layout
        buffer.reserveCapacity(layout.fixedSize + 64)
        buffer.append(contentsOf: repeatElement(0, count: layout.fixedSize))
    }

    /// Encodes the record's next field.
    @inlinable
    public mutating func encodeField<F: CASField>(_ value: F) {
        let field = layout!.placements[nextField]
        let refsBefore = refs.count
        if field.fixedSize >= 0 {
            fixedSlot = field.fixedOffset
            value.casEncode(to: &self)
        } else {
            value.casEncode(to: &self)
            writeU32(buffer.count, at: field.byteEndOffset)
        }
        if field.fixedRefs >= 0 {
            precondition(refs.count - refsBefore == field.fixedRefs, "\(F.self) wrote the wrong number of refs")
        } else {
            writeU32(refs.count, at: field.refEndOffset)
        }
        nextField += 1
    }

    /// Finishes the current record.
    @usableFromInline
    mutating func endRecord() -> CASRecordLayout {
        guard let layout else {
            preconditionFailure("no record was started")
        }
        precondition(nextField == layout.fields.count, "not every field of \(layout.typeName) was encoded")
        return layout
    }

    /// Finishes the record and stores it as the node object of type `type` in
    /// `store`.
    ///
    /// Referenced nodes that live in another store are imported first. Traps
    /// if the store fails, which only a persistent store can.
    public mutating func sealNode<T: CASRecord>(_ type: T.Type, in store: CASStore) -> CASNodeStorage {
        _ = endRecord()
        do {
            let schema = try store.caskitState.schemaRef(for: T._casLayout, in: store)
            return try CASNodeStorage.store(record: buffer, refs: refs, schema: schema, in: store)
        } catch {
            fatalError("CASKit: failed to store \(T.self): \(error)")
        }
    }

    /// Finishes the record as a detached SubNode value.
    public mutating func finishSubNode() -> CASFieldDecoder {
        _ = endRecord()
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
