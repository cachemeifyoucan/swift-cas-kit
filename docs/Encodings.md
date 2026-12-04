# Choosing an encoding

CASKit offers three ways to put values in a CAS. They share the store, the
object model, and the rules that make IDs trustworthy (section "Rules every
encoding follows"), and differ in how much of the encoding you write yourself.

| | Use it for | You write | You get |
|---|---|---|---|
| **1. Macros**: `@CASNode`, `@CASSubNode` | Data models whose shape is known at compile time: build graphs, configurations, results, indexes | Annotated structs | Encoding, O(1) field reads, setters and `update`, validation, round trip, schema versioning, `memoize` |
| **2. Custom `CASField`** | A field type with a better encoding than the generic one | `casLayout`, `casEncode`, `casDecode`, `casValidate` | The rest of level 1, around your field |
| **3. A codec on CASCore** | Data with its own in-memory representation, or whose shape is only known at run time: syntax trees, file systems, IR | The whole object format | Full control: one-pass encodings, your own memoization, your own object granularity |

Start at level 1, and drop to a lower level only for what measurements show
needs it.

## 1. Macros

Use `@CASNode` and `@CASSubNode` when:

- **The types are yours,** and you can make them CASKit types: the value lives
  in the CAS, and the struct is a view of it.
- **The shape is static:** fields, and their types, are known at compile time.
- **Reads are selective:** code reads some fields of some values. Field reads
  are O(1) on the stored bytes; nothing is decoded until read.
- **Values are compared, hashed, edited, cached, or persisted more than they
  are built and read in full.** That's where the cost model pays off
  ([Benchmarks.md](Benchmarks.md)): IDs, equality, and incremental persistence
  are orders of magnitude cheaper than serializing, while building is about
  4× slower than building plain structs and computing a binary hash.

Don't use them when:

- **The data already has an in-memory representation you don't own,** such as
  `RawSyntax`. Macros would mean a parallel set of types and a conversion
  anyway; convert with a codec (level 3) instead.
- **The shape is dynamic or uniform:** a tree whose node kinds are data (296
  syntax kinds, each a list of slots) is one generic record, not hundreds of
  annotated types.
- **Everything is read every time.** If each use decodes the whole value,
  random-access records only add overhead; a sequential encoding decoded in one
  pass is smaller and faster.

### Choosing nodes and SubNodes

Object granularity is the main decision, and it's a trade-off:

- **A node (`@CASNode`)** is an object: it has its own ID, is stored once
  wherever it occurs, and bounds the cost of an edit. It costs a 32-byte digest,
  a hash computation, and a store insertion.
- **A SubNode (`@CASSubNode`)** costs nothing but its bytes, but is only
  identified, shared, and changed as part of its node.

Make a type a node if its values are useful as cache keys on their own, or are
often shared or edited independently; make it a SubNode otherwise. Values of a
few dozen bytes or less are almost always SubNodes.

## 2. Custom `CASField` conformances

Write one when a field's generic encoding is wasteful or slow, for example:

- a value with a natural fixed-size layout, such as a source range packed into
  8 bytes, which then takes no offset in its record;
- a large homogeneous collection with a compact representation, such as sorted
  integers delta-encoded, or a bit set;
- a type that needs a canonical form the generic code doesn't know, such as a
  path that must be normalized.

A conformance declares:

- `casLayout`: whether its bytes and refs are of fixed or variable size. Fixed
  sizes are stored without offsets.
- `casTypeDescriptor`: its name in schema objects. Change it whenever the
  encoding changes, so old objects stop validating as the new type.
- `casEncode(to:)` and `casDecode(_:)`, through `CASRecordWriter` and
  `CASFieldDecoder`.
- `casValidate(_:_:)`, which must accept exactly the bytes `casEncode` produces
  (see the rules below).
- `casMayContainRefs(visiting:)`, if the type can reference nodes.

Mark `casEncode` and `casDecode` `@inlinable` if they're hot: field access
then specializes in client code.

## 3. A codec on CASCore

SwiftSyntaxCAS is the worked example ([SwiftSyntax.md](SwiftSyntax.md)). A
codec decides:

- **Granularity: a policy.** Which values become objects. Make it a function of
  the data (SwiftSyntaxCAS uses node kinds), never of how a value was built,
  and record it in the schema object: it is part of every ID.
- **The byte format.** Sequential formats (varints, tags with flags, bitmaps)
  are smallest and decode fastest in one pass. Random-access formats (offset
  tables, like CASKit records) cost space but allow reading one field without
  decoding the rest. Pick by how the data is read.
- **The schema object.** Every object references one, describing what the
  format's numbers mean: kind tables, version, policy. It makes IDs specific to
  the format, and lets loading reject objects from another format or version.
- **Memoization.** Two tables make repeated work free:
  - value identity → object, so storing an edited value re-encodes only what
    changed (valid while the values are alive);
  - object → decoded value, so loading shares equal subtrees.
- **Validation.** Check every object on load: schema, bounds, known kinds, and
  canonical form. Remember what was validated.

### Performance notes from SwiftSyntaxCAS

- **Hashing has a per-object cost.** BLAKE3 hashes objects under 1 KiB with its
  portable compression; at a few hundred bytes per object, hashing is 15–20%
  of encoding. Avoid objects of tens of bytes.
- **Profile the target representation, not just the codec.** Decoding into
  `RawSyntax` was first dominated (75%) by the arena's check of whether text was
  already interned; copying each object's data into the arena once, and
  scanning slabs newest first, made loading 3.9× faster.
- **Omit what the format can infer.** Default token text (keywords,
  punctuation) and empty slots were most of the size; leaving them out cut the
  data by a third.
- **Large fan-out needs chunking.** An object holding thousands of refs is
  rewritten on every change to any of them; cut it into content-defined chunks.
- **Key objects by a cheap pre-image.** If a value is derived from input that is
  cheaper to hash than the value is to encode (a syntax tree from its source
  text), cache the input's hash → the object's ID in the action cache. Values
  that didn't change then cost a hash and a lookup. Make the key cover
  everything the derivation depends on, check the assumption against full
  encodings, and only key values large enough for the lookup to pay off.
- **Derived IDs belong in the action cache too.** Interface IDs, or any
  digest computed from an object, can be cached by the object's ID, so each is
  computed once across processes.

### What CASKit should provide to codecs

SwiftSyntaxCAS reimplements pieces CASKit has internally. Proposed public API,
so codecs don't have to:

- **Schema objects:** store a schema's bytes once per store, and check an
  object's schema ref against them, with the verification cached.
- **List chunking:** the content-defined chunking of large arrays of nodes,
  for any list of refs.
- ~~**`memoize` keyed by a `CASID`**~~: done, `memoize(_:inputs:_:)`.
- **A validation memo** per store, for any codec's objects.

## Rules every encoding follows

These make "equal values have equal IDs" hold, which every use of IDs relies on:

1. **Deterministic.** The same value encodes to the same bytes in every
   process: sort unordered collections, normalize floating point, zero padding,
   never encode positions, pointers, or hash-seeded orders.
2. **Canonical.** A value has exactly one valid encoding: minimal varints,
   optional parts present exactly when non-default, objects exactly where the
   policy puts them.
3. **Validated.** Loading accepts only canonical encodings, so objects written
   by someone else can't make two equal values look different, or crash a
   reader.
4. **Versioned.** Anything that changes the meaning of bytes changes the schema
   object, and with it every ID.
