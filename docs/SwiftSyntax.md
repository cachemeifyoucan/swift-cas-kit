# Syntax trees in a CAS: the swift-syntax `CAS` trait

An experimental branch of swift-syntax (`caskit-trait`) adds a `CAS` package
trait. With it, the `SwiftSyntaxCAS` module stores syntax trees in a CASKit
store and loads them back:

```swift
import SwiftParser
import SwiftSyntaxCAS

let cas = SyntaxCAS(store: try .onDisk(path: "/tmp/syntax-cas"))
let id = try cas.store(Parser.parse(source: source))     // the tree's cache key
let tree = try cas.load(id, as: SourceFileSyntax.self)   // validated
let shared = try cas.objectIDs(of: id).intersection(cas.objectIDs(of: other))
```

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
