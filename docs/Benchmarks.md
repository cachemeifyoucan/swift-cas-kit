# CASKit benchmarks

What CASKit costs, compared with plain `Codable` structs, on a workload
shaped like a syntax tree. Reproduce with:

```sh
swift run -c release CASKitBenchmarks                        # the tables below
swift run -c release CASKitBenchmarks --functions 10000      # larger
swift run -c release CASKitBenchmarks --profile build|read   # loop one operation for `sample`
```

Measured on an Apple M1 Ultra (20 cores, 64 GB) running macOS 27.3 with Swift
6.5, in a release build. Numbers are single-threaded.

## Workload

A file of functions; each function has a name, 0–4 parameters, and a body of
statements; each statement has an expression tree of depth up to 3; leaves
and operators are tokens with text and trivia. 10% of statements come from a
small shared pool, as `return nil` or `i += 1` do in real code.

Both models are built from the same generated tree:

| | Plain model | CASKit model |
|---|---|---|
| Token, Expr, Parameter | `struct`, `Codable` | `@CASSubNode` (inline) |
| Statement, Function, File | `struct`, `Codable` | `@CASNode` (one object each) |

Baselines:

- **JSON**: `JSONEncoder` with `.sortedKeys` (deterministic), plus BLAKE3 for a
  cache key.
- **Binary plist**: `PropertyListEncoder`, plus BLAKE3.
- **Hand-written binary**: a direct, length-prefixed encoder and decoder for
  the plain model, plus BLAKE3. This is the fastest way to "serialize when
  needed", so it is the baseline that matters most.

## Results (1,000 functions)

Workload: 1000 functions × 8 statements, expression depth 3, 10% shared statements
Tree: 8000 statements, 74092 tokens, 298.3 KiB of token text
Median of 5 runs; a warm-up run is discarded.

### Time

| Operation                                | Plain Codable               | CASKit           | CASKit / plain                |
|------------------------------------------|-----------------------------|------------------|-------------------------------|
| Build the tree                           | 2.45 ms                     | 47.09 ms         | 19×                           |
| Build it again (all objects exist)       | —                           | 43.82 ms         |                               |
| Read every token                         | 391.8 µs                    | 7.91 ms          | 20×                           |
| Cache key (hand-written binary + BLAKE3) | 5.99 ms                     | 42 ns            | 0.00×                         |
| Cache key (JSON + BLAKE3)                | 278.84 ms                   | 42 ns            | 0.00×                         |
| Cache key (binary plist + BLAKE3)        | 309.72 ms                   | 42 ns            | 0.00×                         |
| Build + cache key                        | 8.44 ms (binary)            | 47.09 ms         | 5.58×                         |
| Compare two equal trees                  | 470.4 µs                    | 42 ns            | 0.00×                         |
| Compare two equal trees, other store     | 470.4 µs                    | 84 ns            | 0.00×                         |
| Rename one function + new cache key      | 5.98 ms (binary)            | 158.3 µs         | 0.03×                         |
| Rename one function + new cache key      | 277.17 ms (JSON)            | 158.3 µs         | 0.00×                         |
| Write to disk                            | 275.41 ms (JSON)            | 9.15 ms (export) | 0.03×                         |
| Write to disk                            | 312.99 ms (plist)           | 9.15 ms (export) | 0.03×                         |
| Write to disk                            | 5.95 ms (binary)            | 9.15 ms (export) | 1.54×                         |
| Build directly on disk                   | —                           | 47.78 ms         | 5.69× of build + binary write |
| Write the renamed tree to the same store | 275.41 ms (JSON)            | 7.95 ms          | 0.03×                         |
| Load from disk, validated                | 205.84 ms (JSON)            | 54.83 ms         | 0.27×                         |
| Load from disk, validated                | 422.53 ms (plist)           | 54.83 ms         | 0.13×                         |
| Load from disk, validated                | 4.44 ms (binary, unchecked) | 54.83 ms         | 12×                           |
| Load from disk, trusted (root only)      | 205.84 ms (JSON)            | 574.7 µs         | 0.00×                         |
| Load from disk + read every token        | 206.00 ms (JSON)            | 9.85 ms          | 0.05×                         |
| Load from disk + read every token        | 5.15 ms (binary)            | 9.85 ms          | 1.91×                         |

### Space

| Representation                     | Plain Codable                                  | CASKit                                     |
|------------------------------------|------------------------------------------------|--------------------------------------------|
| In memory (malloc bytes in use)    | 6.68 MiB (7004736 B)                           | 4.03 MiB (4229504 B)                       |
| Serialized                         | 6.70 MiB JSON, 3.90 MiB plist, 1.58 MiB binary | 2.90 MiB data + 16141 refs in 7144 objects |
|   … counting a digest per ref      |                                                | 3.39 MiB                                   |
| On disk (store's own accounting)   | 6.70 MiB (JSON)                                | 4.01 MiB                                   |
| On disk (allocated blocks)         | 6.70 MiB (JSON)                                | 6.00 MiB (files total 37.00 GiB, sparse)   |
| Growth after renaming one function | 6.70 MiB (rewrite)                             | 2 objects, 425 B data; 4.5 KiB on disk     |

### Per object

- 7144 objects: 1 file, 1000 functions, 6140 distinct statements (of 8000), and 3 schemas
- 425 B of data per object on average
- Memory per object in the in-memory store: 592 B (data, refs, index, and allocator slack)

### At 10,000 functions

Everything scales linearly, except two operations that touch the file's
single list of 10,000 function refs:

| Operation | Binary baseline | CASKit |
|---|---|---|
| Build the tree | 29.9 ms (+ 58.9 ms for the key) | 487.5 ms |
| Read every token | 4.17 ms | 81.0 ms |
| Rename one function + new cache key | 59.6 ms | 1.55 ms |
| Growth on disk after the rename | 15.9 MiB rewrite | 40.4 KiB |
| Load from disk + read every token | 50.4 ms | 95.8 ms |
| In memory | 67.1 MiB | 38.6 MiB |

## What the numbers say

**Where CASKit wins, by orders of magnitude:** whatever its content
addressing does, it gets for free.

- *Cache keys and equality* are a 32-byte read and an O(1) comparison: 42 ns,
  against 6 ms to serialize and hash, and 0.5 ms to compare deeply.
- *Edits* create new objects only on the path to the change: renaming a
  function stores 2 objects. A new cache key for the edited tree costs 158 µs,
  against 6 ms to re-serialize and re-hash.
- *Incremental persistence*: writing the edited tree to the store that has the
  original adds 4.5 KiB, against rewriting a 1.6 MiB file.
- *Opening is lazy*: a trusted open is 0.6 ms regardless of size, and objects
  are read from the memory-mapped store only when visited.

**Where it is comparable:**

- *Memory*: the in-memory store holds the tree in 60% of the memory of the
  plain structs (4.0 versus 6.7 MiB): one copy of each distinct statement,
  and no per-value heap allocations for strings and arrays.
- *Size*: 2.9 MiB of object data, between binary plist (3.9) and the
  hand-written binary format (1.6); see below for why it is larger than the
  latter.
- *Load and read everything from disk*: 1.9× the hand-written binary decoder.

**Where it is slower:**

- *Building* is 19× slower than building plain structs, and 5.6× slower than
  building them and computing a binary cache key. That's the price of
  encoding and hashing up front, plus overhead (below).
- *Reading every token* is 20× slower than plain structs, which are just
  memory loads.
- *Full validation* on load is 12× the unchecked binary decoder. A store
  remembers what it has validated, so opening the same objects again through
  the same `CASStore` is O(1); a newly opened store validates again.

So CASKit pays off when values are compared, hashed, edited, cached, or
persisted more than they are built and read in full — the situation of
build systems and incremental compilers — and not for short-lived values
that are built and read once.

## Where the time goes

`sample` profiles of the build and read loops (`--profile`), after the
optimizations in commit 18d76ca:

**Build**

| Share | What |
|---|---|
| ~15% | BLAKE3 (portable compression: nodes are under 1 KiB, below where SIMD applies) |
| ~17% | Copying SubNode records into their parents, once per nesting level |
| ~25% | malloc/free: a writer buffer and a fragment for every SubNode value |
| ~10% | ARC |

Rebuilding when every object already exists costs almost the same (43.8
versus 47.1 ms), so storing objects is a small part.

**Read**

| Share | What |
|---|---|
| ~23% | Creating Swift `String`s from stored UTF-8 (validation and copying) |
| ~10% | Decoding field ranges from the record's offsets |
| ~15% | ARC on decoders and values (more, counting value destruction) |

## Known overheads, and how to remove them

In rough order of expected gain:

1. **Copies at each nesting level.** A SubNode is encoded into a fragment,
   then copied into its parent, and again into the grandparent. Fragments
   that reference child fragments and are gathered once at seal (design
   section 9) would copy each byte once.
2. **One fragment allocation per SubNode.** A task-local builder arena would
   remove most of the malloc traffic.
3. **Strings on read.** A zero-copy accessor (a `UTF8Span` or a string view
   over the stored bytes) avoids creating `String`s for code that only
   inspects text.
4. **Size of the encoding.** Every variable-size field costs a 4-byte end
   offset, and every SubNode field 4 more for its ref range, because SubNode
   layouts are always treated as variable (to keep recursive types simple).
   Offsets sized to the record (u16 for records under 64 KiB) and SubNode
   layouts known to have no refs would bring the encoding close to the
   hand-written binary size.
5. **Large lists.** A list of nodes is one object, so editing one element
   rewrites all its refs: 40 KiB for a file of 10,000 functions. Chunking
   lists into a content-defined tree (design section 13) bounds this.
6. **Export** re-stores every object (LLVM's generic `importObject`); skipping
   objects the destination already has would make it proportional to what is
   missing.
