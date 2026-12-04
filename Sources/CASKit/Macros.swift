@_exported import CASCore

/// Makes a struct a CASKit node: each value is stored as a CAS object of its
/// own, and has a ``CASNodeProtocol/casID``.
///
/// ```swift
/// @CASNode
/// struct Function {
///     var name: String
///     var parameters: [Parameter]  // @CASSubNode: stored inline
///     var body: Block              // @CASNode: stored as a ref
/// }
///
/// let f = Function(name: "f", parameters: [], body: body)  // stored in CASStore.current
/// let id = f.casID
/// let same = try Function(casID: id)                         // round trip, validated
/// ```
///
/// The struct's stored properties become accessors over the stored object, so
/// a value is just a reference to its object. Properties must be `var`, have
/// an explicit type that conforms to ``CASField``, and no initial value. The
/// macro generates a memberwise initializer with a trailing `in store:`
/// parameter, and a conformance to ``CASNodeProtocol``.
///
/// Setting a property stores a new object for the new value; objects for the
/// unchanged fields' nodes are shared. To change several fields at once, use
/// the generated `update { draft in ... }`, which stores the result once.
/// `String` properties also get a `$name` view that reads the stored UTF-8
/// without creating a `String`.
///
/// - Parameter name: The name the type is stored under in schema objects.
///   Defaults to the struct's name. Values of types with the same name and
///   layout have the same encoding.
@attached(
    member,
    names: named(_casNode),
    named(_casTypeName),
    named(_casLayout),
    named(init),
    named(Draft),
    named(draft),
    named(update)
)
@attached(memberAttribute)
@attached(extension, conformances: CASNodeProtocol)
public macro CASNode(name: String? = nil) = #externalMacro(module: "CASKitMacros", type: "CASNodeMacro")

/// Makes a struct a CASKit SubNode: values are encoded inline in the node that
/// contains them, instead of as objects of their own.
///
/// Use SubNodes for small values that aren't useful as cache keys on their
/// own, such as tokens or names: they cost no object, digest, or ref. A SubNode
/// has no `casID`, but ``CASSubNodeProtocol/promoted(in:)`` stores one as an
/// object of its own, and ``CASSubNodeProtocol/contentID(in:)`` computes the
/// ID it would have.
///
/// The requirements on properties are those of ``CASNode(name:)``. The
/// memberwise initializer has no `in store:` parameter: a new SubNode value
/// just holds its fields, and is encoded, once, directly into the node that
/// contains it when that node is built.
@attached(
    member,
    names: named(_casSubNode),
    named(_casTypeName),
    named(_casLayout),
    named(init),
    named(_CASFields),
    named(_casMutableFields),
    named(_casMayContainRefs),
    named(_casHasRefs)
)
@attached(memberAttribute)
@attached(extension, conformances: CASSubNodeProtocol)
public macro CASSubNode(name: String? = nil) = #externalMacro(module: "CASKitMacros", type: "CASSubNodeMacro")

/// Implementation detail of ``CASNode(name:)`` and ``CASSubNode(name:)``.
@attached(accessor, names: named(get), named(set))
@attached(peer, names: prefixed(`$`))
public macro _CASProperty(_ index: Int, subNode: Bool = false) =
    #externalMacro(module: "CASKitMacros", type: "CASPropertyMacro")
