import CASCore
import Synchronization

/// Chunked encoding of large arrays of nodes.
///
/// An array of more than ``directLimit`` nodes doesn't keep its element refs
/// in the enclosing object. They go into chunk objects instead, cut at
/// content-defined boundaries: a chunk ends after an element whose ID's low
/// bits are all ones, or when it reaches ``maxChunkSize``. If there are still
/// more than ``directLimit`` chunks, the chunks are chunked the same way, and
/// so on. Changing one element then rewrites only the chunks on its path,
/// and inserting one moves no boundary but its own.
///
/// Chunk objects reference the list-chunk schema at ref 0. A leaf chunk's
/// other refs are elements and it has no data; an interior chunk's are
/// chunks, and its data is the cumulative element count after each (u32).
///
/// A chunked array's payload is `[u32 element count][u32 chunk count]
/// [u32 cumulative count per chunk]`, and its refs are the top-level chunks.
/// A direct array has an empty payload, and its refs are the elements.
@usableFromInline
enum CASListChunking {
    @usableFromInline static let directLimit = 256
    static let maxChunkSize = 256
    static let boundaryMask: UInt64 = 63
    static let schemaBytes = Array("caskit.list-chunk.v1\n".utf8)

    /// Whether a chunk ends after an item with ID `id`.
    static func isBoundary(_ id: CASID) -> Bool {
        id.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian } & boundaryMask == boundaryMask
    }

    /// The sizes of the chunks `ids` are cut into.
    static func chunkSizes(_ ids: [CASID]) -> [Int] {
        var sizes: [Int] = []
        var size = 0
        for id in ids {
            size += 1
            if isBoundary(id) || size == maxChunkSize {
                sizes.append(size)
                size = 0
            }
        }
        if size > 0 {
            sizes.append(size)
        }
        return sizes
    }

    /// Stores the chunk tree for `elements` and returns its top level: the
    /// chunks, and the number of elements each holds.
    static func build(_ elements: [CASRefEntry]) throws(CASError) -> [(entry: CASRefEntry, count: Int)] {
        var level = elements.map { (entry: $0, count: 1) }
        var isLeaf = true
        repeat {
            let ids = level.map { $0.entry.store.id(of: $0.entry.ref) }
            var next: [(entry: CASRefEntry, count: Int)] = []
            var start = 0
            for size in chunkSizes(ids) {
                let items = level[start..<(start + size)]
                start += size
                // A chunk lives in the store of its first item.
                let store = items.first!.entry.store
                var refs = [try store.caskitState.listChunkSchemaRef(in: store)]
                var data: [UInt8] = []
                var total = 0
                for item in items {
                    refs.append(try item.entry.ref(in: store))
                    total += item.count
                    if !isLeaf {
                        withUnsafeBytes(of: UInt32(total).littleEndian) { data.append(contentsOf: $0) }
                    }
                }
                let ref = try store.store(data: data, refs: refs)
                next.append((CASRefEntry(store: store, ref: ref), total))
            }
            level = next
            isLeaf = false
        } while level.count > directLimit
        return level
    }

    /// A leaf chunk: its refs after the schema are elements.
    @usableFromInline
    struct Leaf {
        @usableFromInline let owner: CASObjectOwner
        @usableFromInline let count: Int
    }

    /// The leaf chunks of a chunked array, in order. Traps on missing objects;
    /// validated arrays have none.
    @usableFromInline
    static func leaves(of decoder: CASFieldDecoder) -> [Leaf] {
        var leaves: [Leaf] = []
        func visit(_ entry: CASRefEntry) {
            guard let object = try? entry.store.load(entry.ref) else {
                fatalError("CASKit: list chunk \(entry.store.id(of: entry.ref)) is missing from its store")
            }
            let owner = CASObjectOwner(object)
            if object.dataCount == 0 {
                leaves.append(Leaf(owner: owner, count: object.refCount - 1))
            } else {
                for index in 0..<(object.refCount - 1) {
                    visit(owner.refEntry(at: index))
                }
            }
        }
        for index in 0..<decoder.refCount {
            visit(decoder.refEntry(at: index))
        }
        return leaves
    }

    /// Checks a chunked array: its header, the chunk tree's structure and
    /// counts, and that its chunks are the canonical ones. Returns the leaves.
    static func validate(_ decoder: CASFieldDecoder, _ context: CASValidationContext) throws(CASKitError) -> [Leaf] {
        guard decoder.bytes.count >= 8 else {
            throw context.malformed("chunked array has no header")
        }
        let count = decoder.u32(at: 0)
        let chunkCount = decoder.u32(at: 4)
        guard decoder.bytes.count == 8 + 4 * chunkCount, chunkCount == decoder.refCount, chunkCount > 0 else {
            throw context.malformed("chunked array header doesn't match its \(decoder.refCount) chunks")
        }
        guard count > directLimit, chunkCount <= directLimit else {
            throw context.malformed("array of \(count) elements in \(chunkCount) chunks isn't canonical")
        }

        var leaves: [Leaf] = []
        // Per height: the IDs of the items chunked at that height, in order,
        // and the sizes of the chunks they were cut into.
        var items: [[CASID]] = []
        var sizes: [[Int]] = []

        func visit(_ entry: CASRefEntry) throws(CASKitError) -> (count: Int, height: Int) {
            let object: CASObject?
            do {
                object = try entry.store.load(entry.ref)
            } catch {
                throw .cas(error)
            }
            guard let object else {
                throw .contentMissing(entry.store.id(of: entry.ref))
            }
            guard object.refCount >= 2,
                let schema = try? entry.store.load(object.ref(at: 0)),
                schema.unsafeData.elementsEqual(schemaBytes)
            else {
                throw context.malformed("array chunk \(entry.store.id(of: entry.ref)) isn't a list chunk")
            }
            let owner = CASObjectOwner(object)
            let children = (0..<(object.refCount - 1)).map { owner.refEntry(at: $0) }
            let height: Int
            var total = 0
            if object.dataCount == 0 {
                leaves.append(Leaf(owner: owner, count: children.count))
                height = 0
                total = children.count
            } else {
                guard object.dataCount == 4 * children.count else {
                    throw context.malformed("list chunk counts don't match its children")
                }
                var childHeight: Int?
                for (index, child) in children.enumerated() {
                    let (childCount, height) = try visit(child)
                    guard childHeight == nil || childHeight == height else {
                        throw context.malformed("list chunk tree is unbalanced")
                    }
                    childHeight = height
                    total += childCount
                    let recorded = UInt32(
                        littleEndian: object.unsafeData.loadUnaligned(fromByteOffset: 4 * index, as: UInt32.self)
                    )
                    guard Int(recorded) == total else {
                        throw context.malformed("list chunk count \(recorded) should be \(total)")
                    }
                }
                height = childHeight! + 1
            }
            while items.count <= height {
                items.append([])
                sizes.append([])
            }
            items[height] += children.map { $0.store.id(of: $0.ref) }
            sizes[height].append(children.count)
            return (total, height)
        }

        var total = 0
        var topHeight: Int?
        for index in 0..<chunkCount {
            let (chunkElements, height) = try visit(decoder.refEntry(at: index))
            guard topHeight == nil || topHeight == height else {
                throw context.malformed("list chunk tree is unbalanced")
            }
            topHeight = height
            total += chunkElements
            guard decoder.u32(at: 8 + 4 * index) == total else {
                throw context.malformed("chunked array counts are inconsistent")
            }
        }
        guard total == count else {
            throw context.malformed("chunked array holds \(total) elements, not \(count)")
        }
        // Canonical form: every level was cut by the boundary rule, and only
        // levels with more than `directLimit` items were cut at all.
        for height in items.indices {
            guard items[height].count > directLimit, sizes[height] == chunkSizes(items[height]) else {
                throw context.malformed("array chunks at height \(height) aren't the canonical ones")
            }
        }
        return leaves
    }
}

extension CASKitStoreState {
    /// The ref of the list-chunk schema object in `store`, storing it if
    /// needed.
    func listChunkSchemaRef(in store: CASStore) throws(CASError) -> ObjectRef {
        if let ref = listChunkSchema.withLock({ $0 }) {
            return ref
        }
        let ref = try store.store(data: CASListChunking.schemaBytes)
        listChunkSchema.withLock { $0 = ref }
        return ref
    }
}

extension CASRecordWriter {
    /// Encodes a large array of nodes as a chunked array: the header, and the
    /// top-level chunks as refs.
    @usableFromInline
    mutating func appendChunkedList<E: CASField>(_ elements: [E]) {
        var gather = CASRecordWriter()
        for element in elements {
            element.casEncode(to: &gather)
        }
        do {
            let top = try CASListChunking.build(gather.refs)
            append(UInt32(elements.count))
            append(UInt32(top.count))
            var total = 0
            for chunk in top {
                total += chunk.count
                append(UInt32(total))
            }
            for chunk in top {
                appendRef(chunk.entry)
            }
        } catch {
            fatalError("CASKit: failed to store list chunks: \(error)")
        }
    }
}
