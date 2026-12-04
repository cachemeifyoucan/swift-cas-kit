# CASKit

CASKit lets Swift values live in a **content-addressable store (CAS)** from the
moment they are created. A value's identity is the digest of its content, so:

- its **CASID is a ready-made cache key**, with no separate serialization step;
- **equal values have equal IDs**, so equality is O(1) and equal subtrees of
  large structures are found by comparing IDs;
- reading a field reads the stored bytes directly, without decoding;
- values can be **exported to a persistent or remote CAS** by copying the
  objects that are missing there, without re-encoding.

The planned user-facing API is a pair of macros, `@CASNode` and `@CASSubNode`,
on ordinary Swift structs. The motivating client is
[swift-syntax](https://github.com/swiftlang/swift-syntax): storing syntax trees
in a CAS so they can be cached, serialized, and diffed cheaply.

See [docs/Design.md](docs/Design.md) for the full design.

## Status

| Component | Status |
|---|---|
| `CASCore`: stores, objects, IDs, action cache | Implemented |
| CASKit runtime: encoding, round trip, validation, `memoize` | Implemented |
| `@CASNode` / `@CASSubNode` macros | Implemented |
| Example and benchmarks | Implemented: see [docs/Benchmarks.md](docs/Benchmarks.md) |
| swift-syntax integration | Experimental `CAS` trait: see [docs/SwiftSyntax.md](docs/SwiftSyntax.md) |

## CASKit

```swift
import CASKit

@CASSubNode               // stored inline in the enclosing node
struct Token {
    var text: String
    var trailingSpace: Bool
}

@CASNode                  // each value is a CAS object of its own
struct Statement {
    var tokens: [Token]
}

@CASNode
struct Function {
    var name: Token
    var body: [Statement]
}

@CASNode                  // results are nodes too, so they have IDs
struct StatementCount {
    var value: Int
}

let f = Function(name: Token(text: "f", trailingSpace: false), body: [])  // in CASStore.current
f.casID                                         // the cache key, already computed
f == Function(name: f.name, body: [])           // O(1): the same object

var g = f
g.name.text = "g"                               // stores a new Function; `body` is shared

let disk = try CASStore.onDisk(path: "/tmp/my-cas")
let exported = try f.exported(to: disk)
let reopened = try Function(casID: f.casID, in: disk)   // type-checked and validated

let count = try disk.memoize("statement-count-v1", input: f) { f in
    StatementCount(value: f.body.count)          // cached by the input's ID
}
```

When to use the macros, a custom field encoding, or a codec of your own:
[docs/Encodings.md](docs/Encodings.md).

Properties of `@CASNode` and `@CASSubNode` structs must be `var`s with an
explicit type that conforms to `CASField`: integers, `Bool`, `Float`,
`Double`, `String`, arrays, optionals, dictionaries, sets, `RawRepresentable`
enums (with `extension MyEnum: CASField {}`), and other node and SubNode
types. Node types also get `update { draft in ... }` to change several fields
at once, and every `String` property a zero-copy `$name` view.

## CASCore

`CASCore` is a Swift API over a vendored copy of the LLVM CAS. A `CASStore` is
one of:

- `CASStore.inMemory()`: the builtin CAS, in memory;
- `CASStore.onDisk(path:)`: the builtin CAS, persisted in a directory;
- `CASStore.plugin(path:onDiskPath:options:)`: a dynamic library implementing
  the [LLVM CAS plugin API](https://github.com/swiftlang/llvm-project/blob/next/llvm/include/llvm-c/CAS/PluginAPI_functions.h),
  the same plugins clang and swift-frontend load. A plugin can use its own hash
  function.

The builtin stores hash with BLAKE3, so an object has the same 32-byte ID in
memory, on disk, and when hashed without storing it.

```swift
import CASCore

let cas = CASStore.inMemory()
let leaf = try cas.store(data: Array("hello".utf8))
let root = try cas.store(data: Array("root".utf8), refs: [leaf])

let id = cas.id(of: root)                 // llvmcas://…
let object = try cas.load(root)!          // zero-copy access to the data
object.withUnsafeData { print($0.count) }

let disk = try CASStore.onDisk(path: "/tmp/my-cas")
let exported = try disk.importObject(root, from: cas)
assert(disk.id(of: exported) == id)       // same schema, same ID

try cas.cacheValue(id, forKey: cas.id(of: leaf))   // write-once action cache
```

## Examples and benchmarks

```sh
swift run CASKitExample                       # a tour of the API on a small syntax tree
swift run -c release CASKitBenchmarks         # costs against plain Codable structs
```

[docs/Benchmarks.md](docs/Benchmarks.md) has the results and what they mean.
In short: cache keys, equality, edits, and incremental persistence are orders
of magnitude cheaper than serializing plain structs; building and reading
every field are 4–20× slower.

## Building and testing

Requires a Swift 6.2 or later toolchain.

```sh
swift build
swift test
```

The plugin tests run when `CASKIT_TEST_CAS_PLUGIN` points at a CAS plugin, for
example the one built by
[swift-toolchain-cas-plugin](https://github.com/swiftlang/toolchain-cas-plugin):

```sh
CASKIT_TEST_CAS_PLUGIN=/path/to/libToolchainCASPlugin.dylib swift test
```

macOS and Linux are supported. On Windows the vendored BLAKE3 falls back to its
portable implementation, and the build is untested.

## Package layout

```
Sources/
  CASKit/           The runtime: encoding, validation, round trip, memoize
  CASKitMacros/     @CASNode and @CASSubNode
  CASCore/          Swift API: CASStore, CASObject, CASID, ObjectRef
  CCASCore/         C interface to the vendored LLVM CAS (plain C header)
Examples/           CASKitExample
Benchmarks/         CASKitBenchmarks
ThirdParty/LLVMCAS/
  include/, lib/    LLVM sources vendored from llvm-project (generated)
  import-llvm.d/    Hand-maintained config headers used by the import
  llvm-patch.diff   Local changes applied on top of the vendored sources
Plugins/ImportLLVM/ The `import-llvm` command plugin
Tests/              CASCoreTests, CASKitTests
docs/               Design.md, Encodings.md, Benchmarks.md, SwiftSyntax.md
```

## Updating the vendored LLVM sources

`ThirdParty/LLVMCAS` holds the subset of llvm-project that the builtin and
plugin CAS need, including BLAKE3. The `import-llvm` command plugin copies it
from an llvm-project checkout, then:

- adds `llvm/Config/caskit-prefix.h` to leaf files, which renames the `llvm`
  namespace to `caskit_llvm`;
- renames the BLAKE3 C symbols from `llvm_blake3_*` to `caskit_blake3_*`;
- applies `ThirdParty/LLVMCAS/llvm-patch.diff`.

The renames keep CASKit's copy from colliding with another LLVM in the same
process, such as when CASKit is used from a compiler plugin.

```sh
swift package --disable-sandbox --allow-writing-to-package-directory \
  import-llvm /path/to/llvm-project --branch stable/23.x
```

The current import is from `stable/23.x`. Add new local changes to
`llvm-patch.diff`, and review the diff of the vendored sources before
committing.

The importer is adapted from swift-toolchain-cas-plugin's `import-llvm`
plugin. The vendored LLVM code is under the Apache License v2.0 with LLVM
Exceptions; see `ThirdParty/LLVMCAS/LICENSE.TXT`.
