import CASCore
import Synchronization

/// A type that can be a field of a ``CASNode()`` or ``CASSubNode()`` type.
///
/// CASKit provides conformances for integers, `Bool`, `Float`, `Double`,
/// `String`, `Array`, and `Optional`, and the macros add one to every node and
/// SubNode type. `RawRepresentable` types whose raw value is a `CASField` get
/// an implementation for free: write `extension MyEnum: CASField {}`.
///
/// Encodings must be deterministic: equal values must encode to the same
/// bytes, in every process. ``casValidate(_:_:)`` must accept exactly the
/// encodings ``casEncode(to:)`` produces, so that equal values keep equal IDs
/// even for objects CASKit didn't write.
public protocol CASField: SendableMetatype {
    /// How the encoding uses the enclosing record's bytes and refs.
    static var casLayout: CASFieldLayout { get }

    /// A description of the type for schema objects, such as `Int64` or
    /// `Array<Token>`.
    static var casTypeDescriptor: String { get }

    /// Adds the record types this type encodes inline to a schema.
    static func casDescribe(into builder: inout CASSchemaBuilder)

    /// Whether a value of this type can reference a node. Must not use
    /// `casLayout` for types whose layout depends on this answer; `visiting`
    /// breaks cycles through recursive SubNode types.
    static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool

    /// Encodes the value: a fixed-size value with `writeFixed`, a
    /// variable-size one by appending.
    func casEncode(to writer: inout CASRecordWriter)

    /// Decodes a value from a validated encoding.
    static func casDecode(_ decoder: CASFieldDecoder) -> Self

    /// Checks that `decoder` holds a valid, canonical encoding.
    static func casValidate(_ decoder: CASFieldDecoder, _ context: inout CASValidationContext) throws(CASKitError)
}

extension CASField {
    public static func casDescribe(into builder: inout CASSchemaBuilder) {}

    public static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
        casLayout.refs != .fixed(0)
    }
}

// MARK: - Errors

/// An error opening or validating a CASKit value.
public enum CASKitError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The store reported an error.
    case cas(CASError)
    /// The store doesn't know the object.
    case objectNotFound(CASID)
    /// The store has a ref for the object but not its content.
    case contentMissing(CASID)
    /// The ID belongs to another hash schema than the store's.
    case hashSchemaMismatch(id: CASID, store: CASHashSchema)
    /// The object is a value of another type.
    case typeMismatch(expected: String, found: String, path: String)
    /// The object isn't a valid encoding.
    case malformed(String, path: String)

    public var description: String {
        switch self {
        case .cas(let error):
            "CAS error: \(error)"
        case .objectNotFound(let id):
            "object \(id) not found"
        case .contentMissing(let id):
            "content of object \(id) is missing"
        case .hashSchemaMismatch(let id, let store):
            "ID \(id) is in hash schema '\(id.schema)', but the store uses '\(store)'"
        case .typeMismatch(let expected, let found, let path):
            "expected \(expected), found \(found) at \(path)"
        case .malformed(let reason, let path):
            "malformed encoding at \(path): \(reason)"
        }
    }
}

// MARK: - Validation

/// How much of a value to validate when opening it from a store.
public enum CASValidation: Sendable {
    /// Validate every object reachable from the root, once per store.
    /// Afterwards, every read is safe.
    case full
    /// Validate the root object only, and trust the nodes it references. For
    /// data written by this process, or otherwise trusted.
    case rootOnly
}

/// The state of a validation: what to check, and where.
public struct CASValidationContext {
    let mode: CASValidation
    let state: CASKitStoreState
    private var path: [String]

    init(mode: CASValidation, state: CASKitStoreState, root: String) {
        self.mode = mode
        self.state = state
        self.path = [root]
    }

    /// Runs `body` with `component` appended to the path in error messages.
    public mutating func withPath<R>(
        _ component: String,
        _ body: (inout CASValidationContext) throws(CASKitError) -> R
    ) throws(CASKitError) -> R {
        path.append(component)
        defer { path.removeLast() }
        return try body(&self)
    }

    /// The path to the value being validated, such as `Expr.children[2]`.
    public var currentPath: String {
        path.reduce(into: "") { result, component in
            if component.hasPrefix("[") || result.isEmpty {
                result += component
            } else {
                result += "." + component
            }
        }
    }

    /// An error for a malformed encoding at the current path.
    public func malformed(_ reason: String) -> CASKitError {
        .malformed(reason, path: currentPath)
    }

    /// Throws unless `decoder` has exactly `bytes` bytes and `refs` refs.
    public func expect(_ decoder: CASFieldDecoder, bytes: Int, refs: Int = 0) throws(CASKitError) {
        guard decoder.bytes.count == bytes else {
            throw malformed("expected \(bytes) bytes, found \(decoder.bytes.count)")
        }
        guard decoder.refCount == refs else {
            throw malformed("expected \(refs) refs, found \(decoder.refCount)")
        }
    }
}

extension CASRecordLayout {
    /// Checks a record's structure, then each field.
    func validate(_ decoder: CASFieldDecoder, _ context: inout CASValidationContext) throws(CASKitError) {
        let bytes = decoder.bytes
        guard bytes.count >= fixedSize else {
            throw context.malformed("record of \(bytes.count) bytes is shorter than its \(fixedSize)-byte fixed part")
        }
        // Byte ranges must be in order and cover the record exactly.
        var byteEnd = fixedSize
        var refEnd = 0
        for field in fields {
            if case .variable = field.layout.bytes {
                let end = decoder.u32(at: field.byteEndOffset)
                guard end >= byteEnd, end <= bytes.count else {
                    throw context.malformed("field '\(field.name)' ends at byte \(end), out of order or out of bounds")
                }
                byteEnd = end
            }
            switch field.layout.refs {
            case .fixed(let count):
                refEnd += count
            case .variable:
                let end = decoder.u32(at: field.refEndOffset)
                guard end >= refEnd, end <= decoder.refCount else {
                    throw context.malformed("field '\(field.name)' ends at ref \(end), out of order or out of bounds")
                }
                refEnd = end
            }
        }
        guard byteEnd == bytes.count else {
            throw context.malformed("\(bytes.count - byteEnd) trailing bytes")
        }
        guard refEnd == decoder.refCount else {
            throw context.malformed("expected \(refEnd) refs, found \(decoder.refCount)")
        }
        for (index, field) in fields.enumerated() {
            let fieldDecoder = decoder.field(index, of: self)
            try context.withPath(field.name) { (context) throws(CASKitError) in
                try field.validate(fieldDecoder, &context)
            }
        }
    }
}

// MARK: - Per-store state

/// CASKit's caches for one store, attached to it.
public final class CASKitStoreState: Sendable {
    /// The schema object of each record type, by layout.
    private let schemaRefs = Mutex<[ObjectIdentifier: ObjectRef]>([:])
    /// Schema objects already checked to belong to a layout.
    private let verifiedSchemas = Mutex<[ObjectRef: ObjectIdentifier]>([:])
    /// The list-chunk schema object, once stored.
    let listChunkSchema = Mutex<ObjectRef?>(nil)
    /// Objects already validated as a type.
    private let validated = Mutex<Set<ValidatedKey>>([])

    private struct ValidatedKey: Hashable {
        let ref: ObjectRef
        let layout: ObjectIdentifier
    }

    /// The ref of `layout`'s schema object in `store`, storing it if needed.
    func schemaRef(for layout: CASRecordLayout, in store: CASStore) throws(CASError) -> ObjectRef {
        let key = ObjectIdentifier(layout)
        if let ref = schemaRefs.withLock({ $0[key] }) {
            return ref
        }
        let ref = try store.store(data: layout.schemaBytes)
        schemaRefs.withLock { $0[key] = ref }
        verifiedSchemas.withLock { $0[ref] = key }
        return ref
    }

    /// Checks that `schema` is the schema object of `layout`, without
    /// writing to the store.
    func checkSchema(
        _ schema: ObjectRef,
        in store: CASStore,
        is layout: CASRecordLayout,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        let key = ObjectIdentifier(layout)
        if verifiedSchemas.withLock({ $0[schema] }) == key {
            return
        }
        let object: CASObject?
        do {
            object = try store.load(schema)
        } catch {
            throw .cas(error)
        }
        guard let object else {
            throw .contentMissing(store.id(of: schema))
        }
        let expected = layout.schemaBytes
        guard object.unsafeData.elementsEqual(expected) else {
            let found = CASRecordLayout.typeName(fromSchema: object.unsafeData) ?? "a non-CASKit object"
            if found == layout.typeName {
                throw .typeMismatch(
                    expected: "\(layout.typeName) (current layout)",
                    found: "\(found) (another layout)",
                    path: context.currentPath
                )
            }
            throw .typeMismatch(expected: layout.typeName, found: found, path: context.currentPath)
        }
        verifiedSchemas.withLock { $0[schema] = key }
    }

    func isValidated(_ ref: ObjectRef, as layout: CASRecordLayout) -> Bool {
        validated.withLock { $0.contains(ValidatedKey(ref: ref, layout: ObjectIdentifier(layout))) }
    }

    func markValidated(_ ref: ObjectRef, as layout: CASRecordLayout) {
        _ = validated.withLock { $0.insert(ValidatedKey(ref: ref, layout: ObjectIdentifier(layout))) }
    }
}

extension CASStore {
    /// CASKit's state for this store.
    var caskitState: CASKitStoreState {
        attachment(CASKitStoreState.self) { CASKitStoreState() }
    }

    /// The store new values are created in, unless an initializer is given
    /// one explicitly.
    ///
    /// Defaults to a process-wide in-memory store. Override it for a scope
    /// with `CASStore.$current.withValue(store) { ... }`.
    @TaskLocal public static var current: CASStore = .processDefault

    /// The process-wide in-memory store.
    public static let processDefault = CASStore.inMemory()
}
