import CCASCore

/// An object loaded from a ``CASStore``.
///
/// Loading does not copy: ``withUnsafeData(_:)`` exposes the bytes where the
/// store keeps them (an arena for the in-memory store, a memory-mapped file
/// for the on-disk store). A `CASObject` keeps its store alive.
public struct CASObject: @unchecked Sendable {
    /// The store the object was loaded from.
    public let store: CASStore
    private let raw: cascore_object_t

    init(store: CASStore, raw: cascore_object_t) {
        self.store = store
        self.raw = raw
    }

    /// The object's ref in ``store``.
    public var ref: ObjectRef {
        ObjectRef(cascore_object_get_ref(raw))
    }

    /// The object's ID.
    public var id: CASID {
        store.id(of: ref)
    }

    /// The number of bytes of data.
    public var dataCount: Int {
        cascore_object_get_data(raw).size
    }

    /// Calls `body` with the object's data, without copying it.
    ///
    /// The buffer stays valid for as long as the store is alive, but must not
    /// be used after `body` returns unless the caller keeps the store alive
    /// some other way.
    public func withUnsafeData<R, E>(
        _ body: (UnsafeRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let data = cascore_object_get_data(raw)
        defer { withExtendedLifetime(store) {} }
        return try body(UnsafeRawBufferPointer(start: data.data, count: data.size))
    }

    /// A copy of the object's data.
    public var data: [UInt8] {
        withUnsafeData { Array($0) }
    }

    /// The objects this object references, in order.
    public var refs: References {
        References(store: store, raw: raw)
    }

    /// The refs of a ``CASObject``.
    public struct References: RandomAccessCollection, @unchecked Sendable {
        // Keeps the store, and so `raw`, alive.
        private let store: CASStore
        private let raw: cascore_object_t
        public let startIndex = 0
        public let endIndex: Int

        init(store: CASStore, raw: cascore_object_t) {
            self.store = store
            self.raw = raw
            self.endIndex = cascore_object_get_num_refs(raw)
        }

        public subscript(position: Int) -> ObjectRef {
            precondition(indices.contains(position), "ref index out of range")
            return ObjectRef(cascore_object_get_ref_at(raw, position))
        }
    }
}
