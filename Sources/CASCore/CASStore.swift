import CCASCore
import Synchronization

/// An error reported by the CAS.
public struct CASError: Error, Equatable, Sendable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }

    /// Takes ownership of a message returned through a C `error` out-parameter.
    init(consuming message: UnsafeMutablePointer<CChar>?) {
        guard let message else {
            self.init("unknown CAS error")
            return
        }
        defer { cascore_string_dispose(message) }
        self.init(String(cString: message))
    }
}

/// A reference to an object in a specific ``CASStore``.
///
/// An `ObjectRef` is a single word with no ownership. It is only meaningful
/// with the store that returned it: comparing refs from different stores, or
/// using a ref with another store, is a programming error. Use ``CASID`` to
/// identify an object across stores.
public struct ObjectRef: Hashable, Sendable, BitwiseCopyable {
    // Same layout as `cascore_ref_t`, so arrays of refs can be passed to C
    // without copying.
    let opaque: UInt64

    init(_ ref: cascore_ref_t) {
        self.opaque = ref.opaque
    }

    var raw: cascore_ref_t { cascore_ref_t(opaque: opaque) }
}

/// A content-addressable object store with its action cache.
///
/// Objects are immutable. Each one is some bytes of data plus an ordered list
/// of references to other objects, and is identified by a ``CASID`` computed
/// from both. Storing the same content twice returns the same object.
///
/// A store is one of:
/// - ``inMemory()``: the builtin CAS, in memory;
/// - ``onDisk(path:)``: the builtin CAS, persisted in a directory;
/// - ``plugin(path:onDiskPath:options:)``: a dynamic library implementing the
///   LLVM CAS plugin API, which may use a different ``CASHashSchema``.
///
/// Stores are thread-safe.
public final class CASStore: @unchecked Sendable {
    let handle: cascore_store_t

    /// The schema this store computes IDs in.
    public let hashSchema: CASHashSchema

    /// State that layers built on CASCore attach to the store.
    private let attachments = Mutex<[ObjectIdentifier: AnyObject]>([:])

    private init(handle: cascore_store_t) {
        self.handle = handle
        let schema = cascore_store_get_hash_schema(handle)
        defer { cascore_string_dispose(schema) }
        self.hashSchema = CASHashSchema(identifier: String(cString: schema))
    }

    deinit {
        cascore_store_dispose(handle)
    }

    /// Creates a builtin store that keeps its objects in memory for as long as
    /// it is alive.
    public static func inMemory() -> CASStore {
        CASStore(handle: cascore_store_create_in_memory())
    }

    /// Creates or opens a builtin persistent store in the directory at `path`.
    public static func onDisk(path: String) throws(CASError) -> CASStore {
        var error: UnsafeMutablePointer<CChar>?
        guard let handle = cascore_store_create_on_disk(path, &error) else {
            throw CASError(consuming: error)
        }
        return CASStore(handle: handle)
    }

    /// Loads the CAS plugin at `path` and creates a store with it.
    ///
    /// The plugin is a dynamic library implementing the LLVM CAS plugin C API
    /// (`llvm-c/CAS/PluginAPI_functions.h`), the same API clang and swift-frontend
    /// load with `-cas-plugin-path`.
    ///
    /// - Parameters:
    ///   - onDiskPath: The directory the plugin keeps its data in.
    ///   - options: Plugin-specific options, passed in key order.
    public static func plugin(
        path: String,
        onDiskPath: String,
        options: [String: String] = [:]
    ) throws(CASError) -> CASStore {
        let options = options.sorted { $0.key < $1.key }
        var error: UnsafeMutablePointer<CChar>?
        let handle = withCStrings(options.map(\.key)) { names in
            withCStrings(options.map(\.value)) { values in
                cascore_store_create_plugin(path, onDiskPath, names, values, options.count, &error)
            }
        }
        guard let handle else {
            throw CASError(consuming: error)
        }
        return CASStore(handle: handle)
    }

    // MARK: Objects

    /// Stores an object, or finds the existing one with the same content.
    public func store(data: UnsafeRawBufferPointer, refs: [ObjectRef] = []) throws(CASError) -> ObjectRef {
        var ref = cascore_ref_t()
        var error: UnsafeMutablePointer<CChar>?
        let failed = refs.withUnsafeBufferPointer { refs in
            refs.withMemoryRebound(to: cascore_ref_t.self) { refs in
                cascore_store_put(handle, cascore_data_t(data), refs.baseAddress, refs.count, &ref, &error)
            }
        }
        if failed {
            throw CASError(consuming: error)
        }
        return ObjectRef(ref)
    }

    /// Stores an object, or finds the existing one with the same content.
    public func store(data: some Sequence<UInt8>, refs: [ObjectRef] = []) throws(CASError) -> ObjectRef {
        try withContiguousBytes(data) { (buffer) throws(CASError) in try store(data: buffer, refs: refs) }
    }

    /// Stores an object, or finds the existing one with the same content, and
    /// returns it loaded.
    public func storeObject(data: UnsafeRawBufferPointer, refs: [ObjectRef] = []) throws(CASError) -> CASObject {
        var object = cascore_object_t()
        var error: UnsafeMutablePointer<CChar>?
        let failed = refs.withUnsafeBufferPointer { refs in
            refs.withMemoryRebound(to: cascore_ref_t.self) { refs in
                cascore_store_put_object(handle, cascore_data_t(data), refs.baseAddress, refs.count, &object, &error)
            }
        }
        if failed {
            throw CASError(consuming: error)
        }
        return CASObject(store: self, raw: object)
    }

    /// Stores an object, or finds the existing one with the same content, and
    /// returns it loaded.
    public func storeObject(data: some Sequence<UInt8>, refs: [ObjectRef] = []) throws(CASError) -> CASObject {
        try withContiguousBytes(data) { (buffer) throws(CASError) in try storeObject(data: buffer, refs: refs) }
    }

    /// Loads an object.
    ///
    /// - Returns: `nil` if the store has a ref for the object but not its
    ///   content.
    public func load(_ ref: ObjectRef) throws(CASError) -> CASObject? {
        var object = cascore_object_t()
        var error: UnsafeMutablePointer<CChar>?
        switch cascore_store_load(handle, ref.raw, &object, &error) {
        case CASCORE_LOOKUP_FOUND:
            return CASObject(store: self, raw: object)
        case CASCORE_LOOKUP_NOT_FOUND:
            return nil
        default:
            throw CASError(consuming: error)
        }
    }

    /// The ID of the object `ref` points to.
    public func id(of ref: ObjectRef) -> CASID {
        var digest = cascore_digest_t()
        var error: UnsafeMutablePointer<CChar>?
        if cascore_store_get_digest(handle, ref.raw, &digest, &error) {
            // Only possible for a plugin with digests over `CASID.maxByteCount`.
            fatalError("\(CASError(consuming: error))")
        }
        return CASID(schema: hashSchema, digest)
    }

    /// The ref for `id`, if this store knows the object.
    ///
    /// - Returns: `nil` if the store doesn't know `id`, or if `id` belongs to
    ///   another hash schema.
    public func ref(for id: CASID) -> ObjectRef? {
        guard id.schema == hashSchema else { return nil }
        var ref = cascore_ref_t()
        guard cascore_store_get_ref(handle, id.digest, &ref) else { return nil }
        return ObjectRef(ref)
    }

    /// Copies the object `ref` from `source` into this store, along with every
    /// object it references.
    ///
    /// Within one hash schema, objects this store already has are skipped with
    /// everything they reference, so the cost is proportional to what is
    /// missing. Between schemas, objects are re-hashed with this store's
    /// schema; the IDs then differ.
    ///
    /// - Returns: The ref of the object in this store.
    public func importObject(_ ref: ObjectRef, from source: CASStore) throws(CASError) -> ObjectRef {
        var result = cascore_ref_t()
        var error: UnsafeMutablePointer<CChar>?
        if cascore_store_import(handle, source.handle, ref.raw, &result, &error) {
            throw CASError(consuming: error)
        }
        return ObjectRef(result)
    }

    /// The ID an object with `data` and references to `refs` would have in
    /// this store, computed without storing it.
    ///
    /// Only builtin stores can do this; the plugin API has no way to hash
    /// without storing, so plugin stores throw.
    public func hashObject(data: some Sequence<UInt8>, refs: [CASID] = []) throws(CASError) -> CASID {
        try checkSchema(of: refs)
        let digests = refs.map(\.digest)
        var digest = cascore_digest_t()
        var error: UnsafeMutablePointer<CChar>?
        let failed = withContiguousBytes(data) { data in
            digests.withUnsafeBufferPointer { digests in
                cascore_store_hash_object(
                    handle,
                    cascore_data_t(data),
                    digests.baseAddress,
                    digests.count,
                    &digest,
                    &error
                )
            }
        }
        if failed {
            throw CASError(consuming: error)
        }
        return CASID(schema: hashSchema, digest)
    }

    /// The printed form of `id` in this store's format.
    public func printID(_ id: CASID) throws(CASError) -> String {
        try checkSchema(of: [id])
        var error: UnsafeMutablePointer<CChar>?
        guard let printed = cascore_store_print_digest(handle, id.digest, &error) else {
            throw CASError(consuming: error)
        }
        defer { cascore_string_dispose(printed) }
        return String(cString: printed)
    }

    /// Parses an ID printed by ``printID(_:)``.
    public func parseID(_ printed: String) throws(CASError) -> CASID {
        var digest = cascore_digest_t()
        var error: UnsafeMutablePointer<CChar>?
        if cascore_store_parse_digest(handle, printed, &digest, &error) {
            throw CASError(consuming: error)
        }
        return CASID(schema: hashSchema, digest)
    }

    /// The size of the store's persistent data in bytes, or `nil` for stores
    /// that don't report one, such as the in-memory store.
    public func storageSize() throws(CASError) -> UInt64? {
        var size: UInt64 = 0
        var found = false
        var error: UnsafeMutablePointer<CChar>?
        if cascore_store_get_storage_size(handle, &size, &found, &error) {
            throw CASError(consuming: error)
        }
        return found ? size : nil
    }

    // MARK: Attachments

    /// Returns the instance of `type` attached to this store, creating it with
    /// `create` on first use.
    ///
    /// Layers built on CASCore use this to keep per-store state, such as
    /// caches, that lives exactly as long as the store.
    public func attachment<T: AnyObject & Sendable>(_ type: T.Type, create: () -> T) -> T {
        attachments.withLock { attachments in
            if let existing = attachments[ObjectIdentifier(type)] {
                return unsafeDowncast(existing, to: T.self)
            }
            let created = create()
            attachments[ObjectIdentifier(type)] = created
            return created
        }
    }

    // MARK: Action cache

    /// The value cached for `key`, if any. Keys and values are IDs in this
    /// store's hash schema.
    public func cachedValue(forKey key: CASID) throws(CASError) -> CASID? {
        try checkSchema(of: [key])
        var value = cascore_digest_t()
        var error: UnsafeMutablePointer<CChar>?
        switch cascore_actioncache_get(handle, key.digest, &value, &error) {
        case CASCORE_LOOKUP_FOUND:
            return CASID(schema: hashSchema, value)
        case CASCORE_LOOKUP_NOT_FOUND:
            return nil
        default:
            throw CASError(consuming: error)
        }
    }

    /// Caches `value` for `key`.
    ///
    /// Each key maps to at most one value, forever: caching the same value
    /// again succeeds, and caching a different value throws.
    public func cacheValue(_ value: CASID, forKey key: CASID) throws(CASError) {
        try checkSchema(of: [key, value])
        var error: UnsafeMutablePointer<CChar>?
        if cascore_actioncache_put(handle, key.digest, value.digest, &error) {
            throw CASError(consuming: error)
        }
    }

    private func checkSchema(of ids: [CASID]) throws(CASError) {
        if let id = ids.first(where: { $0.schema != hashSchema }) {
            throw CASError("ID \(id) has hash schema '\(id.schema)', but the store uses '\(hashSchema)'")
        }
    }
}

/// Calls `body` with a C array of C strings for `strings`.
private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>>?) -> R) -> R {
    let copies: [UnsafeMutablePointer<CChar>] = strings.map { string in
        let utf8 = string.utf8CString
        let copy = UnsafeMutablePointer<CChar>.allocate(capacity: utf8.count)
        utf8.withUnsafeBufferPointer { copy.initialize(from: $0.baseAddress!, count: $0.count) }
        return copy
    }
    defer {
        for copy in copies {
            copy.deallocate()
        }
    }
    return copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { body($0.baseAddress) }
}
