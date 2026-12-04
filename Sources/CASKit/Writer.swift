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
    private var frames: [Frame] = []

    private struct Frame {
        let layout: CASRecordLayout
        let start: Int
        let refBase: Int
        var nextField = 0
    }

    public init() {}

    /// The number of bytes written so far.
    public var byteCount: Int { buffer.count }

    /// The number of refs written so far.
    public var refCount: Int { refs.count }

    // MARK: Records

    /// Starts a record of type `layout`.
    public mutating func beginRecord(_ layout: CASRecordLayout) {
        frames.append(Frame(layout: layout, start: buffer.count, refBase: refs.count))
        buffer.append(contentsOf: repeatElement(0, count: layout.fixedSize))
    }

    /// Encodes the record's next field.
    public mutating func encodeField<F: CASField>(_ value: F) {
        let frame = frames[frames.count - 1]
        let field = frame.layout.fields[frame.nextField]
        let refsBefore = refs.count
        switch F.casLayout.bytes {
        case .fixed:
            fixedSlot = frame.start + field.fixedOffset
            value.casEncode(to: &self)
        case .variable:
            value.casEncode(to: &self)
            writeU32(buffer.count - frame.start, at: frame.start + field.byteEndOffset)
        }
        switch F.casLayout.refs {
        case .fixed(let count):
            precondition(refs.count - refsBefore == count, "\(F.self) wrote the wrong number of refs")
        case .variable:
            writeU32(refs.count - frame.refBase, at: frame.start + field.refEndOffset)
        }
        frames[frames.count - 1].nextField += 1
    }

    /// Finishes the current record.
    public mutating func endRecord() {
        let frame = frames.removeLast()
        precondition(
            frame.nextField == frame.layout.fields.count,
            "not every field of \(frame.layout.typeName) was encoded"
        )
    }

    /// Finishes the record and stores it as the node object of type `type` in
    /// `store`.
    ///
    /// Referenced nodes that live in another store are imported first. Traps
    /// if the store fails, which only a persistent store can.
    public mutating func sealNode<T: CASRecord>(_ type: T.Type, in store: CASStore) -> CASNodeStorage {
        endRecord()
        precondition(frames.isEmpty, "sealNode must finish the outermost record")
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
        precondition(frames.isEmpty, "finishSubNode must finish the outermost record")
        let fragment = CASFragment(bytes: buffer, refs: refs)
        return CASFieldDecoder(
            owner: .fragment(fragment),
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
        withUnsafeBytes(of: value.littleEndian) { bytes in
            for (index, byte) in bytes.enumerated() {
                buffer[fixedSlot + index] = byte
            }
        }
        fixedSlot += MemoryLayout<T>.size
    }

    /// Writes raw bytes at the current fixed slot, and moves the slot past them.
    public mutating func writeFixed(bytes: UnsafeRawBufferPointer) {
        buffer.withUnsafeMutableBytes { buffer in
            UnsafeMutableRawBufferPointer(rebasing: buffer[fixedSlot..<(fixedSlot + bytes.count)])
                .copyMemory(from: bytes)
        }
        fixedSlot += bytes.count
    }

    /// Appends variable-size bytes.
    public mutating func append(bytes: UnsafeRawBufferPointer) {
        buffer.append(contentsOf: bytes)
    }

    /// Appends variable-size bytes.
    public mutating func append(bytes: some Sequence<UInt8>) {
        buffer.append(contentsOf: bytes)
    }

    /// Appends a little-endian integer.
    @inlinable
    public mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
    }

    /// Appends `count` zero bytes, and returns the offset of the first one.
    public mutating func appendZeros(_ count: Int) -> Int {
        let offset = buffer.count
        buffer.append(contentsOf: repeatElement(0, count: count))
        return offset
    }

    /// Overwrites a u32 at `offset`.
    public mutating func writeU32(_ value: Int, at offset: Int) {
        precondition(value >= 0 && value <= Int(UInt32.max), "record too large")
        withUnsafeBytes(of: UInt32(value).littleEndian) { bytes in
            for (index, byte) in bytes.enumerated() {
                buffer[offset + index] = byte
            }
        }
    }

    /// Appends a ref to a node.
    public mutating func appendRef(_ entry: CASRefEntry) {
        refs.append(entry)
    }

    /// Encodes `value` as a standalone value, not as a record field: a
    /// fixed-size value gets fresh space, a variable-size one appends.
    public mutating func encodeValue<F: CASField>(_ value: F) {
        if case .fixed(let size) = F.casLayout.bytes {
            fixedSlot = appendZeros(size)
        }
        value.casEncode(to: &self)
    }

    /// Copies an encoded value, bytes and refs.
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
