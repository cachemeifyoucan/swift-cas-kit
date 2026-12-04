# CASKit benchmarks

What CASKit costs, compared with plain `Codable` structs, on a workload
shaped like a syntax tree. Reproduce with:

```sh
swift run -c release CASKitBenchmarks                        # the tables below
swift run -c release CASKitBenchmarks --functions 10000      # larger
swift run -c release CASKitBenchmarks --profile build|read   # loop one operation for `sample`
```

Measured on an Apple M1 Ultra (20 cores, 64 GB) running macOS 27.3 with Swift
6.5, in a release build. Numbers are single-threaded, and vary by about 10%
between runs.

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
| Build the tree                           | 2.40 ms                     | 34.34 ms         | 14×                           |
| Build it again (all objects exist)       | —                           | 33.76 ms         |                               |
| Read every token                         | 445.4 µs                    | 8.93 ms          | 20×                           |
| Read every token, `$` string views       | 445.4 µs                    | 7.34 ms          | 16×                           |
| Cache key (hand-written binary + BLAKE3) | 5.79 ms                     | 83 ns            | 0.00×                         |
| Cache key (JSON + BLAKE3)                | 273.26 ms                   | 83 ns            | 0.00×                         |
| Cache key (binary plist + BLAKE3)        | 310.53 ms                   | 83 ns            | 0.00×                         |
| Build + cache key                        | 8.19 ms (binary)            | 34.34 ms         | 4.20×                         |
| Compare two equal trees                  | 528.7 µs                    | 41 ns            | 0.00×                         |
| Compare two equal trees, other store     | 528.7 µs                    | 83 ns            | 0.00×                         |
| Rename one function + new cache key      | 6.02 ms (binary)            | 222.0 µs         | 0.04×                         |
| Rename one function + new cache key      | 271.85 ms (JSON)            | 222.0 µs         | 0.00×                         |
| Write to disk                            | 271.58 ms (JSON)            | 8.81 ms (export) | 0.03×                         |
| Write to disk                            | 311.56 ms (plist)           | 8.81 ms (export) | 0.03×                         |
| Write to disk                            | 5.87 ms (binary)            | 8.81 ms (export) | 1.50×                         |
| Build directly on disk                   | —                           | 37.29 ms         | 4.51× of build + binary write |
| Write the renamed tree to the same store | 271.58 ms (JSON)            | 55.2 µs          | 0.00×                         |
| Load from disk, validated                | 205.60 ms (JSON)            | 56.56 ms         | 0.28×                         |
| Load from disk, validated                | 422.72 ms (plist)           | 56.56 ms         | 0.13×                         |
| Load from disk, validated                | 4.57 ms (binary, unchecked) | 56.56 ms         | 12×                           |
| Load from disk, trusted (root only)      | 205.60 ms (JSON)            | 692.2 µs         | 0.00×                         |
| Load from disk + read every token        | 206.55 ms (JSON)            | 10.17 ms         | 0.05×                         |
| Load from disk + read every token        | 4.99 ms (binary)            | 10.17 ms         | 2.04×                         |

### Space

| Representation                     | Plain Codable                                  | CASKit                                     |
|------------------------------------|------------------------------------------------|--------------------------------------------|
| In memory (malloc bytes in use)    | 6.68 MiB (7007424 B)                           | 3.28 MiB (3441344 B)                       |
| Serialized                         | 6.70 MiB JSON, 3.90 MiB plist, 1.58 MiB binary | 2.18 MiB data + 16179 refs in 7164 objects |
|   … counting a digest per ref      |                                                | 2.68 MiB                                   |
| On disk (store's own accounting)   | 6.70 MiB (JSON)                                | 3.28 MiB                                   |
| On disk (allocated blocks)         | 6.70 MiB (JSON)                                | 5.00 MiB (files total 37.00 GiB, sparse)   |
| Growth after renaming one function | 6.70 MiB (rewrite)                             | 3 objects, 441 B data; 1.0 KiB on disk     |

### Per object

- 7164 objects: 1 file, 1000 functions, 6140 distinct statements (of 8000), and 3 schemas
- 319 B of data per object on average
- Memory per object in the in-memory store: 480 B (data, refs, index, and allocator slack)

### At 10,000 functions

Everything scales linearly. The file's 10,000 functions are a chunked list
(see "Large lists" below), so an edit stays small on disk:

| Operation | Binary baseline | CASKit |
|---|---|---|
| Build the tree | 30.3 ms (+ 60 ms for the key) | 367 ms |
| Read every token | 4.25 ms | 87.3 ms (73.1 ms with `$` views) |
| Rename one function + new cache key | 60.6 ms | 2.34 ms |
| Growth on disk after the rename | 15.9 MiB rewrite | 2.4 KiB |
| Write the renamed tree to the same store | 54 ms | 0.14 ms |
| Load from disk + read every token | 50.3 ms | 105 ms |
| In memory | 67.1 MiB | 31.5 MiB |
| Stored data | 15.9 MiB | 21.6 MiB |

## What the numbers say

**Where CASKit wins, by orders of magnitude:** whatever its content
addressing does, it gets for free.

- *Cache keys and equality* are a digest read and an O(1) comparison: under
  100 ns, against 6 ms to serialize and hash, and 0.5 ms to compare deeply.
- *Edits* create new objects only on the path to the change: renaming a
  function stores 3 objects (the function, a list chunk, the file). A new
  cache key for the edited tree costs 0.2 ms, against 6 ms to re-serialize
  and re-hash.
- *Incremental persistence*: writing the edited tree to the store that has
  the original takes 55 µs and adds 1 KiB, against rewriting a 1.6 MiB file.
- *Opening is lazy*: a trusted open is 0.7 ms regardless of size, and objects
  are read from the memory-mapped store only when visited.

**Where it is comparable:**

- *Memory*: the in-memory store holds the tree in half the memory of the
  plain structs (3.3 versus 6.7 MiB): one copy of each distinct statement,
  and no per-value heap allocations for strings and arrays.
- *Size*: 2.2 MiB of object data, between the hand-written binary format
  (1.6) and binary plist (3.9).
- *Load and read everything from disk*: 2× the hand-written binary decoder.

**Where it is slower:**

- *Building* is 14× slower than building plain structs, and 4.2× slower than
  building them and computing a binary cache key: CASKit encodes and hashes
  every node up front.
- *Reading every token* is 16–20× slower than plain structs, which are just
  memory loads.
- *Full validation* on load is 12× the unchecked binary decoder. A store
  remembers what it has validated, so opening the same objects again through
  the same `CASStore` is O(1); a newly opened store validates again.

So CASKit pays off when values are compared, hashed, edited, cached, or
persisted more than they are built and read in full — the situation of
build systems and incremental compilers — and not for short-lived values
that are built and read once.

## Progress

At 1,000 functions, from the first measured version (after the first
optimization pass, commit 18d76ca) to now:

| | Then | Now | Change |
|---|---|---|---|
| Build the tree | 47.1 ms | 34.3 ms | 1.4× faster |
| Read every token | 7.9 ms | 7.3 ms (`$` views) | 1.1× faster |
| Stored data | 2.90 MiB | 2.18 MiB | 25% smaller |
| In memory | 4.03 MiB | 3.28 MiB | 19% smaller |
| Write the renamed tree to the same store | 7.95 ms | 55 µs | 140× faster |

What changed:

- **SubNodes are encoded once.** A new SubNode value holds its fields in a
  generated class; it is encoded directly into the node that contains it,
  instead of into a fragment that each enclosing level copied again.
- **SubNode types that can't reach a node** drop their ref bookkeeping: 4
  bytes per SubNode field and array element.
- **Export skips** objects the destination already has, with their subtrees.
- **Large arrays of nodes are chunked** (below).
- **`$name` views** read stored strings without creating `String`s.

## Where the time goes

`sample` profiles of the build and read loops (`--profile`):

**Build**

| Share | What |
|---|---|
| ~16% | BLAKE3 (portable compression: nodes are under 1 KiB, below where SIMD applies) |
| ~15% | Appending to and growing record buffers |
| ~14% | ARC |
| ~8% | malloc/free |

Rebuilding when every object already exists costs about the same (33.8
versus 34.3 ms), so storing objects is a small part.

**Read**

| Share | What |
|---|---|
| ~20% | Creating Swift `String`s from stored UTF-8 (avoided with `$` views) |
| ~20% | ARC on decoders and values |
| ~8% | Decoding field ranges from the record's offsets |
| ~6% | Materializing arrays of elements |

## Large lists

An array of more than 256 nodes stores its element refs in chunk objects cut
at content-defined boundaries (a chunk ends after an element whose ID's low 6
bits are set, so 64 elements on average, and at most 256), in a tree if
needed. Changing or inserting an element rewrites only the chunks on its
path: at 10,000 functions, a rename adds 2.4 KiB on disk instead of 40 KiB.

The CPU cost of that edit is still linear in the array's length, though
(2.3 ms at 10,000 functions): the `[Function]` getter decodes every element,
and the setter re-chunks them all. A lazy list type, whose subscript setter
rewrites only one chunk, would make it logarithmic.

## Remaining overheads

In rough order of expected gain:

1. **Hashing** is now the largest single cost of building (16%). It is
   inherent, but BLAKE3's per-call overhead dominates for small nodes;
   hashing a node's refs and data in one call, without the intermediate
   `CASID` conversions, would trim it.
2. **ARC on decoders.** Each field read copies a decoder holding a strong
   reference to its owner. Borrowing (`~Copyable` or `borrowing` views) would
   remove most of the retain/release pairs.
3. **Buffer growth** while encoding: records start with a guessed capacity.
   Sizing them from the previous encoding of the same type would avoid most
   reallocations.
4. **Encoding size**: every variable-size field costs a 4-byte end offset.
   Offsets sized to the record (u16 for records under 64 KiB) would bring the
   encoding close to the hand-written binary size.
5. **Lists**: a lazy list type, so editing one element of a large array costs
   O(log n) instead of O(n) (see above).
