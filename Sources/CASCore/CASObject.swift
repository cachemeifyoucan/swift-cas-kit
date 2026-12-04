import CCASCore

/// An object loaded from a ``CASStore``.
///
/// Loading does not copy: ``unsafeData`` and ``withUnsafeData(_:)`` expose the
/// bytes where the store keeps them (an arena for the in-memory store, a
/// memory-mapped file for the on-disk store). A `CASObject` keeps its store
/// alive, and with it the data.
public struct CASObject: @unchecked Sendable {
    /// The store the object was loaded from.
    public let store: CASStore

    /// The object's ref in ``store``.
    public let ref: ObjectRef

    /// The object's data, where the store keeps it.
    ///
    /// The buffer is valid for as long as ``store`` is alive. Holding on to
    /// this `CASObject` keeps the store alive; holding on to only the buffer
    /// does not.
    public let unsafeData: UnsafeRawBufferPointer

    /// The number of objects this object references.
    public let refCount: Int

    private let raw: cascore_object_t

    init(store: CASStore, raw: cascore_object_t) {
        self.store = store
        self.raw = raw
        self.ref = ObjectRef(cascore_object_get_ref(raw))
        let data = cascore_object_get_data(raw)
        self.unsafeData = UnsafeRawBufferPointer(start: data.data, count: data.size)
        self.refCount = cascore_object_get_num_refs(raw)
    }

    /// The object's ID.
    public var id: CASID {
        store.id(of: ref)
    }

    /// The number of bytes of data.
    public var dataCount: Int {
        unsafeData.count
    }

    /// Calls `body` with the object's data, without copying it.
    ///
    /// The buffer stays valid for as long as the store is alive, but must not
    /// be used after `body` returns unless the caller keeps the store alive
    /// some other way.
    public func withUnsafeData<R, E>(
        _ body: (UnsafeRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        defer { withExtendedLifetime(store) {} }
        return try body(unsafeData)
    }

    /// A copy of the object's data.
    public var data: [UInt8] {
        Array(unsafeData)
    }

    /// The ref at `index` in the object's refs.
    public func ref(at index: Int) -> ObjectRef {
        precondition(index >= 0 && index < refCount, "ref index out of range")
        return ObjectRef(cascore_object_get_ref_at(raw, index))
    }

    /// The objects this object references, in order.
    public var refs: References {
        References(object: self)
    }

    /// The refs of a ``CASObject``.
    public struct References: RandomAccessCollection, Sendable {
        private let object: CASObject
        public var startIndex: Int { 0 }
        public var endIndex: Int { object.refCount }

        init(object: CASObject) {
            self.object = object
        }

        public subscript(position: Int) -> ObjectRef {
            object.ref(at: position)
        }
    }
}
