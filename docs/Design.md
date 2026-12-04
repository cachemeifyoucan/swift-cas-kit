# CASKit design

Status: `CASCore`, the CASKit runtime, and the macros are implemented, with
the differences listed in section 15. CASSyntax is an experimental
swift-syntax package trait ([SwiftSyntax.md](SwiftSyntax.md)). See
[Benchmarks.md](Benchmarks.md) for measured costs.

## 1. Goals

CASKit stores Swift values in a content-addressable store (CAS) as their
canonical representation, instead of serializing them into one when needed.

- **CASID as cache key.** Every stored value has an ID derived from its
  content, available without a separate encode-and-hash pass.
- **Cheap equality and diffing.** Equal values have equal IDs, so `==` is
  O(1), and two large structures can be diffed by descending only where IDs
  differ.
- **Zero-copy reads.** A field read is a load from the stored bytes (an arena
  in memory, or a memory-mapped file on disk).
- **Cheap export.** Moving values to another store copies stored objects; it
  never re-encodes them.
- **Round trip.** Given a CASID and a type, reconstruct the value, with
  verification that the object really is a valid value of that type.
- **Pluggable storage.** Any CAS implementing the LLVM CAS plugin API works,
  including ones with a different hash function.

The motivating client is swift-syntax: syntax trees whose identical subtrees
share storage and IDs, can be cached by ID, and can be diffed by ID
(section 12).

### Non-goals (for now)

- Reference types. Classes have identity; CAS objects don't. Only value types
  are supported.
- Cycles. A content hash can't describe a cycle (section 11).
- Schema migration. A layout change produces new IDs (section 6.3); reading
  values written with an older layout is future work.

### The cost model

Storing in a CAS from the start doesn't make encoding free. It moves the cost
to construction time: each node is encoded once and hashed once. What you gain:

- **No export pass.** Exporting copies objects; nothing is re-encoded.
- **O(1) equality.** Deep `==` and `hash(into:)` compare refs or IDs.
- **Cheap IDs after an edit.** After a change, only the changed path is
  re-hashed; unchanged subtrees keep their IDs.
- **Free sharing.** Sealed values are immutable and `Sendable`, so they can be
  shared across tasks, and across processes by ID.

The main design lever is **granularity**, meaning which values become their
own CAS object (sections 5 and 10). A tiny struct as its own object costs more
than the struct itself: a 32-byte digest plus index overhead for a few bytes of
data. Object boundaries should match the boundaries you want as cache keys,
units of equality, and units of edit cost.

## 2. The CAS model

CASKit uses the LLVM CAS object model:

- **Objects.** An object is some bytes of data plus an ordered list of
  references to other objects. Objects are immutable.
- **CASID.** An object's ID is a hash over the number of refs, the refs' IDs,
  the data size and the data, computed in some **hash schema**. Because sizes
  are hashed, moving bytes between the refs and the data always changes the ID.
- **ObjectRef.** A one-word handle for an object inside one store. It is
  cheaper than a `CASID`, but meaningless outside its store.
- **Action cache.** A key-to-value map of IDs. Each key maps to at most one
  value, forever: putting a different value for an existing key is an error.
- **Graph shape.** The object graph is a DAG. Since an ID depends on its
  children's IDs, a stored object can never reference itself, directly or
  indirectly.

## 3. Layers

| Layer | Contents | Status |
|---|---|---|
| CASSyntax | `RawSyntax` ↔ CAS codec, diff (section 12) | Designed |
| CASKit macros | `@CASNode`, `@CASSubNode` (section 5) | Designed |
| CASKit runtime | Encoding, builders, readers, validation, store registry, current store (sections 6–11) | Designed |
| `CASCore` | `CASStore`, `CASObject`, `CASID`, action cache | Implemented |
| `CCASCore` | C interface (plain C header) | Implemented |
| Vendored LLVM | `ObjectStore`, `InMemoryCAS`, `OnDiskCAS`, `PluginCAS`, `ActionCache`, BLAKE3 | Implemented |

The CASKit runtime and the swift-syntax codec share one encoding, so a syntax
tree and a user's `@CASNode` struct can reference each other.

## 4. Stores and hash schemas (CASCore)

### 4.1 Store kinds

| Store | Hash schema | Digest | Hash without storing |
|---|---|---|---|
| `CASStore.inMemory()` | `llvm.cas.builtin.v2[BLAKE3]` | 32 bytes | yes |
| `CASStore.onDisk(path:)` | `llvm.cas.builtin.v2[BLAKE3]` | 32 bytes | yes |
| `CASStore.plugin(path:onDiskPath:options:)` | chosen by the plugin | up to 128 bytes | no |

Plugins implement the C API in `llvm-c/CAS/PluginAPI_functions.h`, the same
plugins clang and swift-frontend load. That is how CASKit supports alternative
storage (for example a remote cache service) and alternative hash functions.

### 4.2 Consequences of pluggable hashing

- **IDs belong to a schema.** A `CASID` carries its `CASHashSchema`. IDs are
  equal only if both the schema and the digest are equal. A store rejects IDs
  of another schema: `ref(for:)` returns `nil`, and the action cache throws.
- **Import re-hashes.** `importObject(_:from:)` stores every object again in
  the destination's schema. Within one schema the IDs don't change; across
  schemas they do, but the graph round-trips: builtin → plugin → builtin gives
  back the original builtin ID. This is tested.
- **Hashing without storing is builtin-only.** The plugin API has no hash
  function, so `CASStore.hashObject(data:refs:)` throws for plugin stores. The
  runtime uses it for SubNode content IDs (section 5.4); with a plugin store
  those have to be stored to get an ID.
- **No cheap cross-schema equality.** Values in stores with different schemas
  can't be compared by ID. `==` compares (schema, ID) and returns `false`
  across schemas. A structural comparison (walking both graphs) can be added if
  needed.

### 4.3 Store selection and value lifetime (runtime)

- **Current store.** New values are stored in `CASStore.current`, a
  `@TaskLocal` whose default is a process-wide in-memory store. Override it for
  a scope with `CASStore.$current.withValue(disk) { ... }`, or for one value
  with the generated `init(..., in: store)`.
- **Values from different stores.** Building a value whose children live in
  another store imports those children into the target store first.
- **Values don't own their store.** A value holds a store index into a global
  registry, plus an `ObjectRef`. It is `BitwiseCopyable`, with no ARC traffic.
  Stores in the registry stay alive until they are explicitly closed. A
  generation counter makes a value used after its store is closed trap, instead
  of reading freed memory.
- **Lifetime at the CASCore level.** In CASCore itself, a `CASObject` holds its
  `CASStore` strongly, which is simpler and safe. The registry is an
  optimization for the runtime's hot path.

## 5. The data model: `@CASNode` and `@CASSubNode`

```swift
@CASSubNode struct Token { var kind: TokenKind; var text: String; var leading: Trivia; var trailing: Trivia }
@CASSubNode struct Param { var name: Token; var colon: Token; var type: TypeRef }
@CASNode    struct FuncDecl {
  var keyword: Token
  var name: Token
  var params: [Param]       // inline SubNodes
  var body: CodeBlock       // a @CASNode: stored as a ref
}
```

- **`@CASNode`:** each value is its own CAS object, with its own ID.
- **`@CASSubNode`:** a value is encoded inline in the CAS object of the
  enclosing node. It has no stored ID of its own.

### 5.1 Inline or ref

A field's type decides how it is encoded:

| Field type | Encoding |
|---|---|
| A `@CASNode` type | Ref to its object |
| A `@CASSubNode` type | Inline record |
| `@CASSubNode(promoteAbove: n)` | Inline if its encoding is under `n` bytes, otherwise its own object |
| Scalars, `String`, `[UInt8]`, `Optional`, arrays of inline types | Inline |
| `CASList<T>` | Object whose refs are the elements (chunked later; section 13) |
| Other `Codable` types | Inline, through a deterministic binary encoder |

The adaptive form exists for recursive types whose size varies widely: an
expression can be `x` or a 500-line closure.

### 5.2 The canonical-form invariant

**Whether a value is inline or a ref must depend only on its content**, never
on how it was built. The type's policy and the encoded size are both functions
of content, so they are allowed. The construction history must never affect
the encoding. If it did, equal values could get different IDs, and equality
and diffing would break silently.

The same invariant drives the determinism rules (section 6.4), and validation
enforces it on objects CASKit didn't produce (section 8.3).

### 5.3 Why two macros instead of one

Without a granularity choice, every struct becomes an object. That is too
expensive for small values: tokens, names, flags, positions. The split lets a
type author put object boundaries where cache keys and equality checks are
useful.

### 5.4 SubNodes and IDs

A SubNode has no stored ID, but it has a **content ID**: the ID its record
would have as a standalone object, computed with the store's hasher without
storing it. Two SubNodes are equal if their content IDs are equal (or, more
cheaply, if their bytes and refs are equal).

- **A SubNode cannot be a store root**, so it has no `casID` and no
  `exported(to:)`; those exist only on `CASNode` types.
- **Promotion.** `promoted(in:)` stores a SubNode's record as a standalone
  object, whose ID equals its content ID. Only promoted SubNodes can be opened
  from an ID (section 8).
- **Enforcement.** The macros see syntax only, not types, so these rules are
  enforced through protocols: `casID` and `exported(to:)` are only declared on
  `CASNodeProtocol`.

## 6. Encoding

### 6.1 Node objects

A `@CASNode` value is one CAS object:

```
refs: [ schema, child₀, child₁, ... ]      child refs in field order, depth first
data: [ header | root record ]
```

### 6.2 Records

Records are **position-independent**:

- offsets are relative to the start of the record;
- ref indices are relative to the record's ref base (the index of its first
  ref within the object).

So splicing a child record into a parent is a `memcpy` plus appending its refs.
Slicing a record out yields exactly its standalone encoding, which is what
promotion and content IDs use.

```
record := field slots (fixed size, at offsets known per type)
          variable-size region (strings, bytes, inline arrays, inline records)
slot   := scalar value
        | (offset, length) into the variable region
        | ref index (relative to the record's ref base)
        | absent (for optionals; a presence bitmap)
```

- **Field offsets are computed once per type.** The macros see syntax, not
  types, so they can't compute sizes. Each field type conforms to `CASField`
  and reports its slot size and encoding. A type's layout is a `static let`
  computed from those, once, at run time.
- **Field reads stay cheap.** A read is the slot offset plus a load, and for a
  child node, one CAS load.

### 6.3 Schema objects

`refs[0]` of every node object is a **schema object**. It holds the type name,
a layout version, the field names, and each field's encoding. It is a CAS
object too, so:

- **It is stored once per store**, and its ID names the layout exactly.
- **Layout changes are new schemas.** A changed layout gets a new schema ID,
  which changes every value's ID, so old cache entries can't be confused with
  new values.
- **Type checks cost O(1).** Checking a node's type compares `refs[0]` with the
  expected schema ref (section 8).
- **The graph describes itself.** A generic tool can dump any CASKit object by
  following its schema.

### 6.4 Determinism rules

Encodings must be byte-for-byte deterministic:

- little-endian integers, and zero-filled padding;
- floating point normalized (`-0.0` → `0.0`, a single NaN);
- `Dictionary` entries sorted by key, since Swift's iteration order is
  randomized per process;
- `Set` is rejected by the `Codable` fallback, because its unkeyed encoding
  can't be canonicalized reliably; use a sorted wrapper instead;
- no positions, pointers, or other process-specific data.

## 7. Value representation

A macro-annotated struct keeps **one stored property** and turns every
declared property into a computed accessor over it:

```swift
// What @CASNode generates, roughly.
struct FuncDecl {
  var _node: CASNodeStorage          // the only stored property
  var name: Token {
    get { _node.read(Token.self, slot: 1, Self._layout) }
    set { _node = _node.replacing(slot: 1, with: newValue, Self._layout) }
  }
  init(keyword: Token, name: Token, params: [Param], body: CodeBlock,
       in store: CASStore = .current) { ... }
  struct Draft { var keyword: Token; var name: Token; var params: [Param]; var body: CodeBlock }
  static let _schema: CASSchema = ...
}
extension FuncDecl: CASNodeProtocol {}
```

- **No witness table in the value.** A Swift struct never carries one;
  conformances are static per type. A node value is just
  `{ store index, ObjectRef }`.
- **A SubNode value is in one of two states:**
  - *attached*: a view into its enclosing node (node ref, record offset, ref
    base), with zero-copy reads;
  - *detached*: a fragment that isn't in any object yet (section 9).
- **Equality and hashing.** In the same store, `==` compares refs, which is
  O(1) because identical content is one object. Across stores it compares IDs
  within one schema. `hash(into:)` hashes the ID.

## 8. Round trip: opening a value from a CASID

```swift
let decl = try FuncDecl(casID: id, in: store)            // or: store.open(FuncDecl.self, id: id)
assert(decl.casID == id)
let same = try FuncDecl(ref: ref, in: store)
```

### 8.1 Steps and errors

1. **Resolve the ID to a ref.** Fails with `.objectNotFound(id)` if the store
   doesn't know the object, or `.hashSchemaMismatch` if the ID is in another
   schema.
2. **Load the object.** Fails with `.contentMissing(id)` if the store has the
   ref but not the content.
3. **Check the type** by comparing `refs[0]` with `FuncDecl`'s schema object.
   Fails with `.typeMismatch(expected:found:)`. The *found* type name is read
   from the object's own schema object, so the error is readable, for example
   "expected FuncDecl, found StructDecl".
4. **Validate the encoding** (section 8.2). Fails with `.malformed(reason,
   path:)` or `.nonCanonical(reason, path:)`. `path` is the field path from the
   root, for example `body.statements[3].expr`.

### 8.2 Validation depth, and caching it

Property getters can't throw when the property also has a setter, so every
read on an opened value must be valid. Two levels:

- **`.deep` (the default).** Validates every object reachable from the root,
  once. Afterwards every accessor is infallible.
- **`.shallow`.** Validates only the root object and its inline records.
  Children are validated when they are first opened through a field read, and
  a child that fails validation traps. This suits trusted data and very large
  graphs.

Objects are immutable, so **a successful validation is true forever**. The
runtime records validated (schema, object) pairs in a per-store set. Opening
something already validated costs O(1), and deep validation of a graph that
shares subtrees visits each shared object once. The record can be persisted in
the action cache, keyed by the ID of an object containing
`("caskit.validated", schemaID, objectID)`, so persistent stores remember it
across processes.

### 8.3 What validation checks

- **Structure:** slot offsets and lengths are in bounds, ref indices are in
  range, presence bits are consistent, and enum tags are known.
- **Child types:** each child ref's schema matches its field type.
- **Canonical form:** inline-vs-ref follows the policy, dictionary keys are
  sorted, floats are normalized, padding is zero, and no trailing bytes remain.
  This keeps "equal values ⇔ equal IDs" true for objects CASKit didn't write,
  such as ones crafted by hand or produced by another implementation.

### 8.4 Round-trip laws (tested properties)

- `try T(casID: v.casID, in: s) == v`
- `try T(casID: id, in: s).casID == id`
- For any value `v`: decoding the encoding of `v` gives `v`, and encoding is
  deterministic across processes and runs.
- A SubNode opens from an ID only if it was promoted: `try
  Param(casID: p.promoted(in: s), in: s) == p`.

### 8.5 Later: schema evolution

A store may contain values written with older layouts of a type. A future
version can let a type register its older schemas, with a migration, so that
`open` accepts any of them. Until then, a mismatch is a `.typeMismatch` that
names both schemas.

## 9. Construction

Values are built bottom-up:

```swift
let p  = Param(name: .identifier("x"), colon: .colon, type: t)   // detached fragment
let fn = FuncDecl(keyword: .func, name: .identifier("f"), params: [p], body: b)
//      ^ seals: gathers fragments into one buffer, hashes, stores, once
fn.params[0]          // attached view into fn's object
fn.params[0].casID    // compile error: SubNodes have no casID
```

- **Generated initializer.** The memberwise initializer is generated. Custom
  initializers delegate to it. (SE-0400 init accessors can't help: there is no
  "all fields are set, seal now" hook.)
- **Detached fragments.** A detached SubNode is a fragment that refers to its
  child fragments without copying them.
- **One copy at seal.** Sealing a node gathers all of its fragments into one
  fresh buffer, so each byte is copied once. Fragments can be bump-allocated in
  a task-local builder arena. The gather is still needed, because leftover
  fragments in the arena would make the bytes non-canonical.

## 10. Mutation

Values keep Swift value semantics.

- **A setter stores a new object.** It creates a new node object and reassigns
  `_node`. Children are shared, and old versions stay valid, so undo and
  history come for free.
- **Nested edits copy the path.** `fn.body.stmts[2].x = 1` follows Swift's
  get/modify/set order, which creates new objects only along the path to the
  edit.
- **Edits inside a node rewrite that node.** Editing an attached SubNode
  rewrites its enclosing node, at O(node size). The node boundary therefore
  also bounds edit cost.
- **Batch edits.** `fn.update { d in d.name = ...; d.params.append(...) }`
  edits the generated `Draft` (a plain struct) and seals once, instead of once
  per assignment.
- **Later: lazy hashing.** The in-memory store could hold unsealed, uniquely
  referenced drafts that are edited in place (copy-on-write) and hashed only
  when `casID` or export is called. The cost: dedup and O(1) equality wait
  until a node is hashed. This is only worth doing if benchmarks show
  construction cost matters.

## 11. Cycles and navigation: red/green trees

A content hash can't describe a cycle. CASKit therefore separates **green**
values (the immutable, shareable CAS objects, with no parent pointers) from
**red** cursors, which hold the path from a root and so provide `parent`,
siblings, and absolute positions. This is the design swift-syntax uses
(`RawSyntax` is green, `Syntax` is red), and what Roslyn calls red/green
trees.

- **Nothing in the store points upward.** Back edges are never stored; a
  cursor reconstructs them from the path it took.
- **Positions come from cached sizes.** Nodes can cache derived sizes (byte
  length, node count) in their headers. They are a function of content, so
  caching them keeps the encoding canonical, and they make offset computation
  O(depth).

## 12. swift-syntax integration (CASSyntax)

*Implemented as an experimental swift-syntax package trait; see
[SwiftSyntax.md](SwiftSyntax.md) for what was built and measured. It follows
this section, except that the encoding is a compact stream of its own rather
than CASKit records, and large lists aren't chunked yet.*

swift-syntax is already red/green:

- **Green: `RawSyntax`.** Arena-allocated, immutable and shared, with no
  parent and no positions. A layout node is a kind plus child slots; a token
  is a kind, text, trivia, presence and a diagnostic.
- **Red: `Syntax`.** It holds the parent chain and absolute positions.

Consequently, equal subtrees at different file offsets already have identical
green structure, and get identical IDs.

- **One codec, not 300 macros.** Instead of attaching macros to the generated
  node types, a single `RawSyntax ↔ CAS` codec is driven by a per-`SyntaxKind`
  policy (node, subNode or adaptive). It uses the same encoding as the
  runtime. CodeGeneration could later emit the policy as a node trait.
- **Conversion, not replacing storage.** `RawSyntax` children are arena
  pointers, and making SwiftSyntax load them from a CAS would mean rewriting
  its hottest code. The codec converts instead, with memo tables:
  - **Encoding** memoizes `RawSyntax` pointer → `ObjectRef`, scoped to the
    arena's lifetime. Edits and incremental reparses reuse untouched green
    nodes by pointer, so re-encoding an edited tree encodes only the changed
    path, and each green node is encoded at most once.
  - **Decoding** uses the `@_spi(RawSyntax)` factories `RawSyntax.makeLayout`
    and `makeMaterializedToken`, memoized by `ObjectRef`, so equal subtrees
    materialize as one shared green node.
  - **Diffing** compares refs top-down and descends only where they differ.
- **Starting policy:**

  | Policy | Kinds |
  |---|---|
  | node | `SourceFile`, `CodeBlockItem`, `MemberBlockItem`, `CodeBlock`, each `*Decl` |
  | subNode | tokens, trivia, types, attributes, modifiers, parameters, generic clauses |
  | adaptive | `Expr`, `Stmt`, closures |

- **What is stored:**
  - Kinds, slots, token text, trivia pieces, presence, token diagnostics, and
    the nesting-overflow flag.
  - Not positions or node IDs.
  - Trivia is stored as pieces, so trees round-trip exactly
    (`.spaces(2) ≠ .spaces(1), .spaces(1)`).
- **Kind numbering is version-specific.** `SyntaxKind` has no raw value, and
  the `RawTokenKind` order changes between versions. The schema object holds
  the kind tables of one swift-syntax version, so IDs are specific to that
  version. Layouts change between versions anyway.
- **Limitation.** Trees decoded from a CAS lose the parser's lookahead data,
  so they can't seed incremental reparsing.

## 13. Open questions and future work

- **Faster import.** LLVM's generic `importObject` visits the whole reachable
  graph. When both stores share a schema, it could skip subtrees the
  destination already has, making export proportional to what is missing.
- **Large collections.** A collection stored as one object (for example 10k
  `CodeBlockItem`s) re-hashes all child IDs on every edit, about 320 KB here.
  Content-defined chunking (prolly trees) is both canonical and local to the
  edit. Fixed-size chunking is canonical too, but an insert shifts every chunk
  boundary.
- **Freeing in-memory objects.** The in-memory store only grows. Scoped stores
  that are dropped wholesale are enough for a first version; reclaiming
  objects in a long-lived store needs roots and mark-and-sweep.
- **`Span` accessors.** Zero-copy `RawSpan` and `UTF8Span` accessors alongside
  the copying `String` and `Array` getters.
- **Memoization API.** `store.memoize("link-v1", input) { ... }`, keyed by the
  ID of an object containing (function identity, input ID), with the
  action cache's write-once semantics.
- **Benchmarks.** Against the baseline: a plain `Codable` struct encoded and
  hashed only when needed. This is what decides whether CAS-first allocation
  pays off.
- **Windows.** BLAKE3 falls back to its portable code; the build is untested.

## 14. Roadmap

1. **CASCore**: stores (in-memory, on-disk, plugin), objects, IDs with hash
   schemas, action cache. *Done.*
2. **Runtime**: current store, records and node encoding, schema objects,
   builders and fragments, readers, validation with caching, `contentID`,
   `memoize`. *Done, with the differences in section 15.*
3. **Macros**: `@CASNode` and `@CASSubNode`, with generated memberwise init,
   schema and layout, and `init(casID:in:)`. *Done, without `Draft`.*
4. **CASSyntax**: the codec with its policy table, memo tables and diff.
   Validated by parsing swift-syntax's own sources, round-tripping them, and
   measuring bytes per file, encode/decode time, and new objects per edit.
5. **Collections and benchmarks**: `CASList` chunking, and the baseline
   comparison.

## 15. Implementation status

What the implementation does differently from the design above, or doesn't
do yet:

- **Value representation (4.3).** A node value holds one reference to its
  loaded object, which keeps the store alive, instead of a store-registry
  index. Copying a value is one retain; there is no use-after-close hazard.
- **SubNodes (5, 9).** A new SubNode value holds its fields in a
  macro-generated class, and is encoded once, directly into the node that
  contains it; setters are copy-on-write. A SubNode type that can't reach a
  node (the macros check, through recursive types too) has no ref
  bookkeeping in its encoding.
- **Lists (13).** Arrays of more than 256 nodes are chunked with
  content-defined boundaries, as a tree if needed, so edits rewrite only the
  chunks on their path. Validation checks that the chunking is canonical.
  There is no lazy list type yet, so editing an element through the array
  getter and setter still costs O(n) time.
- **Collections.** `Dictionary` and `Set` are stored sorted.
- **Not yet supported:** the adaptive `@CASSubNode(promoteAbove:)` policy,
  enums with associated values, generic record types, property initial
  values, and a `Codable` fallback.
- **Validation (8.2).** `.full` validates everything reachable once and
  remembers it for the lifetime of the `CASStore` instance (it isn't yet
  persisted in the action cache). `.rootOnly` validates the root object and
  trusts the nodes it references; children aren't validated lazily on
  access.
- **Mutation (10).** Setters splice the changed field into a copy of the
  record; node types also have a generated `Draft` and `update { }` that
  store the result once.
- **Export (13).** Within one hash schema, an import skips the objects the
  destination already has, with everything they reference.
- **Memoization (13).** `CASStore.memoize(_:input:_:)` is implemented, keyed
  by the ID of an object naming the function and referencing the input.
- **Strings.** `String` properties get a zero-copy `$name` view.
