# Syntax trees in a CAS: the swift-syntax `CAS` trait

An experimental branch of swift-syntax (`caskit-trait`) adds a `CAS` package
trait. With it, the `SwiftSyntaxCAS` module stores syntax trees in a CASKit
store and loads them back:

```swift
import SwiftParser
import SwiftSyntaxCAS

let cas = SyntaxCAS(store: try .onDisk(path: "/tmp/syntax-cas"))
let file = Parser.parse(source: source)
let id = try cas.store(file, source: source)        // the file's ID
let member = ...                                    // a MemberBlockItemSyntax in `file`
cas.id(of: member)                                  // the member's ID: changes with any edit to it
try cas.interfaceID(of: member)                     // what others see of it: not body or trivia edits
let tree = try cas.load(id, as: SourceFileSyntax.self)   // validated
```

Passing `source` lets storing skip whatever was stored before (see "Text
keys" below), which is what makes IDs cheap enough to compute on every build.

Build and test it with the trait enabled:

```sh
cd swift-syntax                 # next to swift-cas-kit
swift build --traits CAS
swift build --build-tests --traits CAS
xcrun xctest .build/out/Products/Debug/SwiftSyntaxCASTest.xctest
```

Without the trait, `SwiftSyntaxCAS` is an empty module and nothing else in
swift-syntax changes.

## What is stored

Green nodes (`RawSyntax`), not red ones: positions and parents aren't part of
the encoding, so equal subtrees anywhere get the same ID (design section 12).

- **Objects.** A `SyntaxCASPolicy` chooses which kinds of nodes are CAS objects
  of their own; by default source files, code block items, and member block
  items. Every other node is encoded inline in the object of its closest
  ancestor that is one.
- **Encoding.** A compact byte stream, written and read in one pass:
  - a layout node is a tag, its kind, its slot count, a bitmap of the slots
    that hold a child, and the children;
  - a token is a tag with flags (missing, diagnostic, default text, trivia), its
    kind, its text unless it is the kind's default text, and its trivia pieces;
  - a node that is an object is a tag; its ref is the object's next ref.
- **Schema.** Every object references a schema object listing the syntax,
  token, and diagnostic kinds of this swift-syntax version, and the policy's
  object kinds. IDs are therefore specific to both.
- **Validation.** Loading checks every object: its schema, bounds, kinds, and
  that the encoding is the canonical one for the policy (minimal varints,
  default text omitted, objects exactly where the policy puts them), so equal
  trees keep equal IDs even for objects SwiftSyntaxCAS didn't write.
- **Memoization.** Storing remembers the object of every node it stores, by
  node identity, so storing an edited tree only encodes the nodes the edit
  created (edits and incremental reparses reuse the others). Loading remembers
  the node of every object it loads, so equal subtrees are one shared node.

## Text keys

Encoding and hashing a freshly parsed file costs about twice its parse time.
A compiler that parses from scratch pays that on every build, even for files
that didn't change, because memoization by node identity only helps within a
process. Text keys make that cost proportional to what changed:

- **The key.** When storing with `source:`, the root and every object of at
  least 512 bytes of source get a key: a BLAKE3 hash of the object's source
  text, its kind, the kind of the token before it, the format and policy, and a
  `parserContext` string naming the parser configuration.
- **The cache.** The action cache maps the key to the object's ID. A subtree
  whose key is cached costs a hash and a lookup instead of an encoding; an
  unchanged file is one lookup.
- **The assumption.** A node's tree is determined by its kind, its text, and the
  previous token's kind (which matters to the lexer), for a parser version
  (pinned by the stable kind numbers) and configuration. On swift-syntax's
  history, all 95,945 declaration IDs found through text keys matched those of
  a full encoding.
- **The threshold.** Keying a small object costs about what encoding it does,
  so only objects of 512 bytes or more are keyed (`textKeyMinimumLength`).

## Interface IDs

`interfaceID(of:)` returns the ID of what other declarations see of a
declaration:

- tokens without trivia;
- no bodies: of functions, initializers, deinitializers, accessors, and
  computed properties' getters;
- the interface IDs of the objects inside, in place of their contents.

So a body, comment, or whitespace edit keeps a declaration's interface ID, as
does any such edit inside a type's members. Changing a signature, a
property's type or initializer, or any member's interface changes it.
Interface IDs are cached in the action cache by object ID, so each is
computed once.

## Stable kind numbers

Kinds are stored as numbers from an append-only registry, `KindNumbers.txt`,
which `generate-kind-tables.py` extends when swift-syntax changes:

- a syntax kind keeps its number while its name and layout (its slots and their
  types) stay the same, and gets a new one when its layout changes;
- token kinds and token diagnostic kinds are numbered by name;
- numbers are never reused.

The schema object describes only the format and the policy, so IDs survive
swift-syntax versions that don't change the kinds a tree uses, and an object
of a kind whose layout changed fails to load instead of decoding wrongly. A
golden ID test guards the format against accidental changes.

## Policies

| Policy | Objects | Use |
|---|---|---|
| `.default` | Files, code block items (statements too), member block items | Finest sharing: equal statements anywhere are one object |
| `.declarations` | Files, top-level items, members, and each body as a whole | Declaration caches: same change detection, 2.8× fewer objects, 10–20% cheaper IDs |
| `.ignoringTrivia` | As `.default`, without whitespace and comments | Change detection insensitive to formatting; trees don't round-trip |

Options can be combined: `objectKinds`, `ignoresTrivia`, `bodiesAreObjects`,
and `objectsInBodies`.

## Results

swift-syntax's own `Sources` (347 files, 7.1 MiB), in a release build on an
Apple M1 Ultra:

```sh
swift build -c release --build-tests --traits CAS
SWIFTSYNTAX_CAS_BENCHMARK=1 xcrun xctest -XCTest SwiftSyntaxCASTest.SyntaxCASBenchmark \
  .build/out/Products/Release/SwiftSyntaxCASTest.xctest
```

| Operation | Time |
|---|---|
| Parse every file | 107.7 ms |
| Store every tree (in memory) | 305.6 ms |
| Export them to an on-disk store | 55.8 ms |
| Load every tree from disk, validated | 229.3 ms |
| Rename one identifier in the largest file (0.28 MiB) and store it | < 0.1 ms, 2 new objects |
| Re-parse that file instead | 8.2 ms |

| Space | |
|---|---|
| Source | 7.14 MiB |
| Objects | 48,021 unique, for 71,891 item nodes: a third of all items are duplicates |
| Object data | 12.06 MiB and 113,379 refs |
| On disk (the store's accounting) | 20.94 MiB |

With text keys (`store(_:source:)`): each build is a new `SyntaxCAS` over
one store, as a new build process over a persistent cache is, storing
freshly parsed trees. Measured later, at swift-syntax 0d10c43cd (350 files,
7.22 MiB; parse 111.9 ms, store without text keys 303.1 ms), with the
machine at load 6–8:

| Build | Time, all files | As parse time |
|---|---|---|
| Empty cache (first build) | 344.5 ms | 3.1× |
| Unchanged (everything in the cache) | 7.7 ms | 0.069× |
| The largest file edited (one identifier renamed) | 7.6 ms; the edited file 0.6 ms, against 8.2 ms to re-parse it | 0.068× |
| (Without text keys, every object already stored) | 274.0 ms | 2.4× |

So for a tree that is already parsed, a cache key and the incremental write
after an edit are nearly free, and loading a validated tree costs about two
parses. Storing every file from scratch costs about three parses; a fifth of
that is hashing.

Getting there took three fixes, from 891 ms to load and 18.8 MiB of data in the
first version:

- **Arena interning.** `RawSyntaxArena.intern` checks whether text is already
  in the arena by scanning its slabs oldest first, so interning each token's
  text of a large file was quadratic. The decoder now copies each object's data
  into the arena once, with the new SPI `allocateTextBuffer(count:)`, and
  `BumpPtrAllocator.contains` scans newest first, where recently allocated text
  is (both are changes to SwiftSyntax on the branch).
- **Compact tokens.** Flags packed into the tag byte, default text omitted.
- **Slot bitmaps** instead of a byte for each empty slot: most layouts have many
  empty `unexpected` slots.

## Evaluation: a global cache of declaration changes

The goal: detect which parts of a program changed, at the granularity of
declarations (functions, properties, types), not just whole files or modules,
with IDs that can key a cache shared across builds and machines.

### On swift-syntax's own history

`SyntaxCASHistoryEvaluation` replays the last 200 first-parent commits of
swift-syntax's `main`. For each modified file, it stores the old and new
versions and counts the declarations of the new version whose ID the old
version also has. The declarations counted are a file's top-level items and
the members of types and extensions, outside of bodies. *Leaves* contain no
other declaration; *containers* (types, extensions) do. Three IDs are compared:

- **Exact:** the default policy, which changes on any edit.
- **Ignoring trivia:** whitespace and comments left out (`.ignoringTrivia`).
- **Interface:** `interfaceID(of:)`: trivia and bodies left out; the part of a
  declaration that other declarations depend on.

```sh
swift build -c release --build-tests --traits CAS
SWIFTSYNTAX_CAS_HISTORY=200 xcrun xctest -XCTest SwiftSyntaxCASTest.SyntaxCASHistoryEvaluation \
  .build/out/Products/Release/SwiftSyntaxCASTest.xctest
# SWIFTSYNTAX_CAS_POLICY=declarations to evaluate that policy.
```

Hand-written files (529 modified files, 28,773 declarations):

| Declarations keeping their ID | Exact | Ignoring trivia | Interface |
|---|---|---|---|
| All | 91.6% | 91.9% | 95.1% |
| Leaves (functions, properties, ...) | 93.2% | 93.4% | 95.9% |
| Containers (types, extensions) | 84.9% | 85.3% | 91.6% |

Generated files (189 modified files, 67,172 declarations), which CodeGeneration
changes rewrite wholesale, behave similarly: 90.9% exact, 96.0% interface.

Also:

- **Interfaces:** 41% of the declarations that changed at all (hand-written)
  changed only in bodies or trivia, so nothing that depends on them is
  affected.
- **Trivia:** 3.7% of changes are formatting or comments only. swift-syntax
  enforces swift-format, so this is likely higher elsewhere.
- **Cache growth:** each modified file adds 11.7 objects, 3.3 KiB of data.
- **Cost** of the IDs of a freshly parsed file, as a multiple of its parse
  time (hand-written files; the history replayed oldest first, so the cache
  holds only earlier versions):

  | | `.default` | `.declarations` |
  |---|---|---|
  | Without text keys | 2.04× | 1.67× |
  | Text keys, empty cache (first build) | 2.76× | 2.31× |
  | Text keys, modified file | 0.82× | 0.75× |
  | Text keys, unchanged file | 0.057× | 0.056× |

  In a build where most files didn't change, IDs cost about 6% of parsing.
- **Soundness of text keys:** every one of the 95,945 declaration IDs found by
  text keys equals the ID a full encoding gives.

### What works

- **Precision.** Within a modified file, about 92% of declarations keep their ID,
  and 95% their interface. A file-level cache keeps none of them, and a
  module-level one none in the module.
- **Location independence and sharing.** IDs don't depend on positions, so a
  declaration that moves keeps its ID, and identical declarations share one
  everywhere: a third of the items in swift-syntax are duplicates.
- **Merkle propagation.** A container's ID changes exactly when something in it
  does, so a cache can stop descending at the first unchanged ID.
- **Cheap persistence.** An edit adds a few objects to a shared store; no file is
  rewritten.

### What it needs to be a production cache

Done since the first evaluation:

1. ~~IDs must be much cheaper on a fresh parse~~: text keys bring an unchanged
   file to 6% of its parse time, and a modified one to 0.8×.
2. ~~Interface IDs should be built in~~: `interfaceID(of:)`, cached by object.
3. ~~IDs should survive swift-syntax updates~~: stable kind numbers.
4. ~~The policy should match the cache's granularity~~: `.declarations`.

Still open:

- **Dependency-aware keys for semantic caching.** An unchanged ID means the
  declaration's text didn't change, not its meaning. A semantic cache keys a
  declaration by its own ID plus the interface IDs of what it depends on;
  `CASStore.memoize(_:inputs:_:)` takes exactly such a list. Getting the
  dependencies is the compiler's job, as with `swiftdeps` today.
- **First builds** cost 2.3–2.8× parsing to fill the cache. Hashing files in
  parallel, or hashing as the parser builds the tree, would cut that.
- **Large lists** still aren't chunked (see Limitations).

## What it took in swift-syntax

- `Package.swift`: the `CAS` trait, a path dependency on `../swift-cas-kit`, the
  `SwiftSyntaxCAS` target and product, and a test target. The two packages
  depend on each other (CASKit's macros use swift-syntax), which SwiftPM accepts
  because no target depends on itself.
- **macOS 15.** CASKit requires it, and SwiftPM checks deployment targets
  regardless of traits, so the whole package's macOS deployment target is
  raised. Upstream, swift-cas-kit would have to support swift-syntax's older
  deployment targets instead.
- **Kind tables.** `SyntaxKind` and `TokenDiagnostic.Kind` have no raw values,
  so `generate-kind-tables.py` lists their cases from the sources; a kind is
  stored as its index. (The encoder checks once that the enum's tags are those
  indices, and then uses the tag directly.) CodeGeneration could emit this.
- **Two SwiftSyntax changes,** both small and useful on their own: the
  newest-first slab scan, and the `allocateTextBuffer(count:)` SPI.

## Limitations

- **Large lists aren't chunked.** A list of items is one object's refs, so a
  file with thousands of top-level items rewrites all their refs on each edit;
  CASKit's content-defined chunking could be used here too.
- **The path dependency** needs swift-cas-kit checked out next to swift-syntax,
  even without the trait, for package resolution.
- **Tokens are materialized** when loaded: their text lives in the load's arena
  rather than in a source buffer, and incremental reparsing can't use them.
- **Not thread-safe.** A `SyntaxCAS` is used by one thread at a time; several can
  share a store.
- **Tests and `#filePath`.** With compilation caching, `#filePath` is remapped,
  which breaks `SwiftParserTest` (a pre-existing issue, not from this work); the
  CAS tests locate the sources from the working directory instead.
