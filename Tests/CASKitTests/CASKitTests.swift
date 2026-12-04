import CASKit
import Foundation
import Testing

// MARK: - Types under test

enum Color: UInt8, CASField {
    case red
    case green
    case blue
}

@CASSubNode
struct Point {
    var x: Int
    var y: Int
}

@CASNode
struct Shape {
    var name: String
    var points: [Point]
    var children: [Shape]
}

@CASNode
struct Leaf {
    var value: Int
}

/// A node with one field of every supported kind.
@CASNode
struct Everything {
    var int8: Int8
    var int16: Int16
    var int32: Int32
    var int64: Int64
    var uint8: UInt8
    var uint16: UInt16
    var uint32: UInt32
    var uint64: UInt64
    var int: Int
    var uint: UInt
    var bool: Bool
    var float: Float
    var double: Double
    var string: String
    var bytes: [UInt8]
    var ints: [Int]
    var strings: [String]
    var nested: [[Int]]
    var optionalInt: Int?
    var optionalString: String?
    var optionalStrings: [String?]
    var color: Color
    var point: Point
    var points: [Point]
    var leaf: Leaf
    var leaves: [Leaf]
    var optionalLeaf: Leaf?
}

/// A recursive SubNode: the whole tree is stored inline in one object.
@CASSubNode
struct InlineTree {
    var label: String
    var children: [InlineTree]
}

@CASNode
struct InlineTreeRoot {
    var tree: InlineTree
}

@CASNode
struct Floats {
    var a: Double
    var b: Double
}

@CASNode(name: "Versioned")
struct VersionOne {
    var a: Int
}

@CASNode(name: "Versioned")
struct VersionTwo {
    var a: Int
    var b: Int
}

@CASNode
struct Flags {
    var count: Int
    var b: Bool
}

func makeEverything(string: String = "héllo, wörld", leafValue: Int = 7) -> Everything {
    Everything(
        int8: -8,
        int16: -16,
        int32: -32,
        int64: .min,
        uint8: 8,
        uint16: 16,
        uint32: 32,
        uint64: .max,
        int: -1,
        uint: 1,
        bool: true,
        float: 1.5,
        double: -2.25,
        string: string,
        bytes: [0, 1, 2, 255],
        ints: [1, -2, 3],
        strings: ["a", "", "ccc"],
        nested: [[1], [], [2, 3]],
        optionalInt: nil,
        optionalString: "some",
        optionalStrings: ["x", nil, ""],
        color: .blue,
        point: Point(x: 3, y: 4),
        points: [Point(x: 1, y: 2), Point(x: 5, y: 6)],
        leaf: Leaf(value: leafValue),
        leaves: [Leaf(value: 1), Leaf(value: 2)],
        optionalLeaf: Leaf(value: 9)
    )
}

func temporaryStore() throws -> CASStore {
    let url = FileManager.default.temporaryDirectory.appending(path: "CASKitTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return try .onDisk(path: url.path)
}

// MARK: - Fields

@Suite struct FieldTests {
    @Test func everyFieldKindRoundTrips() throws {
        let value = makeEverything()
        #expect(value.int8 == -8)
        #expect(value.int16 == -16)
        #expect(value.int32 == -32)
        #expect(value.int64 == .min)
        #expect(value.uint8 == 8)
        #expect(value.uint16 == 16)
        #expect(value.uint32 == 32)
        #expect(value.uint64 == .max)
        #expect(value.int == -1)
        #expect(value.uint == 1)
        #expect(value.bool == true)
        #expect(value.float == 1.5)
        #expect(value.double == -2.25)
        #expect(value.string == "héllo, wörld")
        #expect(value.bytes == [0, 1, 2, 255])
        #expect(value.ints == [1, -2, 3])
        #expect(value.strings == ["a", "", "ccc"])
        #expect(value.nested == [[1], [], [2, 3]])
        #expect(value.optionalInt == nil)
        #expect(value.optionalString == "some")
        #expect(value.optionalStrings == ["x", nil, ""])
        #expect(value.color == .blue)
        #expect(value.point == Point(x: 3, y: 4))
        #expect(value.points.map(\.y) == [2, 6])
        #expect(value.leaf.value == 7)
        #expect(value.leaves.map(\.value) == [1, 2])
        #expect(value.optionalLeaf?.value == 9)

        let reopened = try Everything(casID: value.casID)
        #expect(reopened == value)
        #expect(reopened.nested == [[1], [], [2, 3]])
    }

    /// The encoding is part of every ID, so it must not change by accident.
    @Test func encodingIsStable() {
        let leaf = Leaf(value: 0x0102_0304)
        #expect(leaf._casNode.object.data == [4, 3, 2, 1, 0, 0, 0, 0])
        #expect(leaf._casNode.object.refCount == 1)  // The schema.

        // Fixed part: name end, points end, children end, children ref end
        // (u32 each); then "ab" and the points table. Points can't hold refs,
        // so neither the field nor the table records ref ends; the children
        // payload is empty, as the list is short.
        let shape = Shape(name: "ab", points: [Point(x: 1, y: 2)], children: [])
        let data = shape._casNode.object.data
        let pointsPayload: [UInt8] = [1, 0, 0, 0] + [24, 0, 0, 0]  // count, byte end
        let point: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0] + [2, 0, 0, 0, 0, 0, 0, 0]
        let fixed: [UInt8] = [18, 0, 0, 0] + [42, 0, 0, 0] + [42, 0, 0, 0] + [0, 0, 0, 0]
        #expect(data == fixed + Array("ab".utf8) + pointsPayload + point)
    }

    @Test func floatsAreCanonical() {
        #expect(Floats(a: -0.0, b: .nan) == Floats(a: 0.0, b: -.nan))
        #expect(Floats(a: -0.0, b: .nan).casID == Floats(a: 0.0, b: .signalingNaN).casID)
    }
}

// MARK: - Identity

@Suite struct IdentityTests {
    @Test func equalValuesAreTheSameObject() {
        let a = makeEverything()
        let b = makeEverything()
        #expect(a == b)
        #expect(a.casID == b.casID)
        #expect(a.casRef == b.casRef)
        #expect(Set([a, b]).count == 1)
        #expect(makeEverything(leafValue: 8) != a)
    }

    @Test func idsAreTheSameInEveryBuiltinStore() throws {
        let disk = try temporaryStore()
        let inDisk = CASStore.$current.withValue(disk) { makeEverything() }
        let inMemory = makeEverything()
        #expect(inDisk.casStore === disk)
        #expect(inDisk.casID == inMemory.casID)
        #expect(inDisk == inMemory)  // Different stores: compared by ID.
    }

    @Test func explicitStoreOverridesCurrent() throws {
        let store = CASStore.inMemory()
        let leaf = Leaf(value: 1, in: store)
        #expect(leaf.casStore === store)
    }

    @Test func childrenFromAnotherStoreAreImported() throws {
        let other = CASStore.inMemory()
        let child = Leaf(value: 42, in: other)
        let target = CASStore.inMemory()
        let parent = Everything(
            int8: 0,
            int16: 0,
            int32: 0,
            int64: 0,
            uint8: 0,
            uint16: 0,
            uint32: 0,
            uint64: 0,
            int: 0,
            uint: 0,
            bool: false,
            float: 0,
            double: 0,
            string: "",
            bytes: [],
            ints: [],
            strings: [],
            nested: [],
            optionalInt: 1,
            optionalString: nil,
            optionalStrings: [],
            color: .red,
            point: Point(x: 0, y: 0),
            points: [],
            leaf: child,
            leaves: [child],
            optionalLeaf: nil,
            in: target
        )
        #expect(parent.leaf.casStore === target)
        #expect(parent.leaf == child)
        #expect(parent.leaves[0].value == 42)
    }

    @Test func concurrentConstructionAgrees() async {
        let ids = await withTaskGroup(of: CASID.self) { group in
            for _ in 0..<16 {
                group.addTask { makeEverything().casID }
            }
            return await group.reduce(into: Set<CASID>()) { $0.insert($1) }
        }
        #expect(ids.count == 1)
    }
}

// MARK: - Mutation

@Suite struct MutationTests {
    @Test func updateStoresOnce() {
        var shape = Shape(name: "old", points: [], children: [])
        shape.update { draft in
            draft.name = "new"
            draft.points.append(Point(x: 1, y: 1))
        }
        #expect(shape == Shape(name: "new", points: [Point(x: 1, y: 1)], children: []))
        #expect(shape.draft().name == "new")
    }

    @Test func stringViews() {
        let shape = Shape(name: "héllo", points: [], children: [])
        #expect(shape.$name == "héllo")
        #expect(shape.$name.utf8Count == "héllo".utf8.count)
        #expect(shape.$name.string == "héllo")

        let detached = Labeled(label: "plain", leaf: Leaf(value: 0))
        #expect(detached.$label == "plain")
        let list = LabeledList(items: [detached], title: "")
        #expect(list.items[0].$label == "plain")
        #expect(list.items[0].$label == detached.$label)
        #expect(list.$title.isEmpty)
    }

    @Test func settersStoreANewValue() {
        let original = makeEverything()
        var changed = original
        changed.string = "a much longer string than before"
        #expect(changed.string == "a much longer string than before")
        #expect(original.string == "héllo, wörld")
        // Fields after the changed one moved; they must read back unchanged.
        #expect(changed.strings == ["a", "", "ccc"])
        #expect(changed.optionalStrings == ["x", nil, ""])
        #expect(changed.points.map(\.x) == [1, 5])
        #expect(changed.leaves.map(\.value) == [1, 2])
        #expect(changed.casID != original.casID)
        #expect(changed == makeEverything(string: "a much longer string than before"))
    }

    @Test func changingRefCountsShiftsLaterRefs() {
        var value = makeEverything()
        value.leaves = [Leaf(value: 10), Leaf(value: 11), Leaf(value: 12)]
        #expect(value.leaves.map(\.value) == [10, 11, 12])
        #expect(value.optionalLeaf?.value == 9)
        value.leaves = []
        #expect(value.leaves.isEmpty)
        #expect(value.optionalLeaf?.value == 9)
        value.optionalLeaf = nil
        #expect(value.optionalLeaf == nil)
        #expect(value.leaf.value == 7)
    }

    @Test func nestedSetters() {
        var shape = Shape(name: "s", points: [Point(x: 1, y: 2)], children: [])
        shape.points[0].y = 20
        #expect(shape.points[0] == Point(x: 1, y: 20))

        var tree = InlineTreeRoot(tree: InlineTree(label: "root", children: [InlineTree(label: "a", children: [])]))
        tree.tree.children[0].label = "renamed"
        #expect(tree.tree.children[0].label == "renamed")
        #expect(tree.tree.label == "root")
    }

    @Test func setterResultEqualsFreshConstruction() {
        var shape = Shape(name: "old", points: [], children: [])
        shape.name = "new"
        #expect(shape == Shape(name: "new", points: [], children: []))
    }
}

// MARK: - Round trip and validation

@Suite struct RoundTripTests {
    @Test func openByID() throws {
        let leaf = Leaf(value: 1)
        let tree = Shape(
            name: "root",
            points: [Point(x: 1, y: 1)],
            children: [Shape(name: "c", points: [], children: [])]
        )
        #expect(try Shape(casID: tree.casID) == tree)
        #expect(try Shape(casID: tree.casID).children[0].name == "c")
        #expect(try Leaf(casID: leaf.casID).value == 1)
        #expect(try Shape(ref: tree.casRef, in: tree.casStore) == tree)
    }

    @Test func wrongTypeIsReported() {
        let leaf = Leaf(value: 1)
        #expect(throws: CASKitError.typeMismatch(expected: "Shape", found: "Leaf", path: "Shape")) {
            try Shape(casID: leaf.casID)
        }
    }

    @Test func wrongChildTypeIsReportedWithItsPath() throws {
        // A Shape whose first child is a Leaf: same encoding shape, wrong schema.
        let store = CASStore.inMemory()
        let valid = Shape(name: "root", points: [], children: [Shape(name: "c", points: [], children: [])], in: store)
        let leaf = Leaf(value: 1, in: store)
        let object = valid._casNode.object
        let refs = (0..<object.refCount).map { object.ref(at: $0) }
        let forged = try store.store(data: object.data, refs: [refs[0], leaf.casRef])
        #expect(throws: CASKitError.typeMismatch(expected: "Shape", found: "Leaf", path: "Shape.children[0]")) {
            try Shape(ref: forged, in: store)
        }
        // Trusting the children skips the check.
        #expect(try Shape(ref: forged, in: store, validation: .rootOnly).name == "root")
    }

    @Test func unknownObjects() {
        let missing = CASID.hashBuiltinObject(data: Array("not stored".utf8))
        #expect(throws: CASKitError.objectNotFound(missing)) { try Leaf(casID: missing) }
        let foreign = CASID(schema: CASHashSchema(identifier: "other"), bytes: missing.bytes)
        #expect(throws: CASKitError.self) { try Leaf(casID: foreign) }
    }

    @Test func layoutChangesAreTypeMismatches() {
        let old = VersionOne(a: 1)
        #expect(
            throws: CASKitError.typeMismatch(
                expected: "Versioned (current layout)",
                found: "Versioned (another layout)",
                path: "Versioned"
            )
        ) {
            try VersionTwo(casID: old.casID)
        }
    }

    /// Objects with the right schema but a non-canonical encoding are rejected.
    @Test(
        arguments: [
            ([1, 0, 0, 0, 0, 0, 0, 0, 2], "Bool must be 0 or 1", "Flags.b"),
            ([1, 0, 0, 0, 0, 0, 0], "record of 7 bytes is shorter than its 9-byte fixed part", "Flags"),
            ([1, 0, 0, 0, 0, 0, 0, 0, 1, 0], "1 trailing bytes", "Flags"),
        ] as [([UInt8], String, String)]
    )
    func malformedEncodings(data: [UInt8], reason: String, path: String) throws {
        let store = CASStore.inMemory()
        let valid = Flags(count: 1, b: true, in: store)
        let schema = valid._casNode.object.ref(at: 0)
        let forged = try store.store(data: data, refs: [schema])
        #expect(throws: CASKitError.malformed(reason, path: path)) {
            try Flags(ref: forged, in: store)
        }
    }

    @Test func invalidUTF8IsRejected() throws {
        let store = CASStore.inMemory()
        let valid = Shape(name: "ok", points: [], children: [], in: store)
        var data = valid._casNode.object.data
        data[16] = 0xFF  // The first byte of "ok".
        let forged = try store.store(data: data, refs: [valid._casNode.object.ref(at: 0)])
        #expect(throws: CASKitError.malformed("String is not valid UTF-8", path: "Shape.name")) {
            try Shape(ref: forged, in: store)
        }
    }
}

// MARK: - Stores

@Suite struct StoreTests {
    @Test func exportAndReopenFromDisk() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "CASKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let value = makeEverything()
        do {
            let disk = try CASStore.onDisk(path: url.path)
            let exported = try value.exported(to: disk)
            #expect(exported.casStore === disk)
            #expect(exported.casID == value.casID)
        }
        let reopened = try CASStore.onDisk(path: url.path)
        let loaded = try Everything(casID: value.casID, in: reopened)
        #expect(loaded == value)
        #expect(loaded.strings == ["a", "", "ccc"])
        #expect(loaded.leaves.map(\.value) == [1, 2])
    }

    @Test func recursiveInlineTree() throws {
        func build(_ depth: Int) -> InlineTree {
            InlineTree(label: "d\(depth)", children: depth == 0 ? [] : [build(depth - 1), build(depth - 1)])
        }
        let root = InlineTreeRoot(tree: build(4))
        #expect(root._casNode.object.refCount == 1)  // Only the schema: everything is inline.
        #expect(root.tree.children[1].children[0].label == "d2")
        #expect(try InlineTreeRoot(casID: root.casID) == root)
    }
}

// MARK: - SubNodes

/// A SubNode that holds a node, so its encoding carries refs.
@CASSubNode
struct Labeled {
    var label: String
    var leaf: Leaf
}

@CASNode
struct LabeledList {
    var items: [Labeled]
    var title: String
}

@Suite struct SubNodeTests {
    @Test func refAnalysis() {
        #expect(!Point._casHasRefs)
        #expect(!InlineTree._casHasRefs)  // Recursive, but never reaches a node.
        #expect(Labeled._casHasRefs)
        #expect(Point.casLayout.refs == .fixed(0))
        #expect(Labeled.casLayout.refs == .variable)
    }

    @Test func subNodesHoldingNodes() throws {
        let list = LabeledList(
            items: [Labeled(label: "a", leaf: Leaf(value: 1)), Labeled(label: "b", leaf: Leaf(value: 2))],
            title: "t"
        )
        #expect(list.items.map(\.leaf.value) == [1, 2])
        #expect(list.title == "t")
        #expect(try LabeledList(casID: list.casID) == list)
        var changed = list
        changed.items[0].leaf = Leaf(value: 10)
        #expect(changed.items.map(\.leaf.value) == [10, 2])
        #expect(changed.title == "t")
    }

    @Test func detachedValuesReadTheirFields() {
        let point = Point(x: 1, y: 2)
        #expect(point._casSubNode.detached != nil)
        #expect(point.x == 1)
        #expect(point.y == 2)
    }

    @Test func copyOnWrite() {
        let a = Point(x: 1, y: 2)
        var b = a
        b.x = 5
        #expect(a.x == 1)
        #expect(b.x == 5)

        // Setting a field of an encoded value detaches a copy.
        let shape = Shape(name: "s", points: [a], children: [])
        var attached = shape.points[0]
        #expect(attached._casSubNode.encoded != nil)
        attached.y = 9
        #expect(attached == Point(x: 1, y: 9))
        #expect(shape.points[0] == a)
    }

    @Test func detachedEqualsAttached() {
        let detached = Point(x: 1, y: 2)
        let shape = Shape(name: "s", points: [detached], children: [])
        let attached = shape.points[0]
        #expect(attached == detached)
        #expect(attached.hashValue == detached.hashValue)
        #expect(Point(x: 1, y: 3) != detached)
    }

    @Test func promotion() throws {
        let point = Point(x: 1, y: 2)
        let id = try point.promoted()
        #expect(try point.contentID() == id)
        #expect(try Point(casID: id) == point)
        #expect(throws: CASKitError.typeMismatch(expected: "Leaf", found: "Point", path: "Leaf")) {
            try Leaf(casID: id)
        }
    }
}

// MARK: - Collections

@CASNode
struct Settings {
    var flags: Set<String>
    var values: [String: Int]
    var nested: [String: [Point]]
}

@Suite struct CollectionTests {
    @Test func dictionariesAndSetsRoundTrip() throws {
        let settings = Settings(
            flags: ["-O", "-g", "-wmo"],
            values: ["jobs": 8, "level": 3],
            nested: ["a": [Point(x: 1, y: 2)], "b": []]
        )
        #expect(settings.flags == ["-O", "-g", "-wmo"])
        #expect(settings.values == ["jobs": 8, "level": 3])
        #expect(settings.nested["a"] == [Point(x: 1, y: 2)])
        #expect(settings.nested["b"] == [])
        #expect(try Settings(casID: settings.casID) == settings)
    }

    @Test func orderDoesNotMatter() {
        var forward: [String: Int] = [:]
        var backward: [String: Int] = [:]
        let keys = (0..<100).map { "key\($0)" }
        for (index, key) in keys.enumerated() { forward[key] = index }
        for (index, key) in keys.enumerated().reversed() { backward[key] = index }
        let a = Settings(flags: Set(keys), values: forward, nested: [:])
        let b = Settings(flags: Set(keys.reversed()), values: backward, nested: [:])
        #expect(a.casID == b.casID)
    }

    @Test func unsortedKeysAreRejected() throws {
        let store = CASStore.inMemory()
        let valid = Settings(flags: ["a", "b"], values: [:], nested: [:], in: store)
        var data = valid._casNode.object.data
        // The flags payload is the array of "a" and "b": swap the two letters.
        let a = try #require(data.firstIndex(of: UInt8(ascii: "a")))
        let b = try #require(data.firstIndex(of: UInt8(ascii: "b")))
        data.swapAt(a, b)
        let forged = try store.store(data: data, refs: [valid._casNode.object.ref(at: 0)])
        #expect(throws: CASKitError.malformed("set elements are not sorted and unique", path: "Settings.flags")) {
            try Settings(ref: forged, in: store)
        }
    }
}

// MARK: - Chunked lists

@CASNode
struct Library {
    var name: String
    var books: [Leaf]
}

@Suite struct ChunkedListTests {
    func library(_ count: Int, in store: CASStore) -> Library {
        Library(name: "lib", books: (0..<count).map { Leaf(value: $0, in: store) }, in: store)
    }

    @Test(arguments: [0, 1, 256, 257, 1000, 70_000])
    func roundTrip(count: Int) throws {
        let store = CASStore.inMemory()
        let value = library(count, in: store)
        let books = value.books
        #expect(books.count == count)
        #expect(books.map(\.value) == Array(0..<count))
        // Short lists keep their refs inline; long ones are chunked.
        let refs = value._casNode.object.refCount - 1
        #expect(count <= 256 ? refs == count : refs <= 256)
        #expect(try Library(ref: value.casRef, in: store) == value)
    }

    @Test func editsRewriteFewChunks() throws {
        let store = CASStore.inMemory()
        let value = library(10_000, in: store)
        var edited = value
        edited.books[5000] = Leaf(value: -1, in: store)
        #expect(edited.books[5000].value == -1)
        #expect(edited.books[4999].value == 4999)
        // The new root and the chunks on the path to the edit are new; the
        // other chunks are shared.
        let old = Set(chunkRefs(value, store))
        let new = chunkRefs(edited, store)
        #expect(new.filter { !old.contains($0) }.count <= 3)
        #expect(try Library(ref: edited.casRef, in: store).books.count == 10_000)
    }

    @Test func insertionMovesFewBoundaries() throws {
        let store = CASStore.inMemory()
        let value = library(10_000, in: store)
        var inserted = value
        inserted.books.insert(Leaf(value: -1, in: store), at: 5000)
        let old = Set(chunkRefs(value, store))
        let new = chunkRefs(inserted, store)
        #expect(new.filter { !old.contains($0) }.count <= 4)
    }

    /// All chunk objects reachable from a library.
    func chunkRefs(_ library: Library, _ store: CASStore) -> [ObjectRef] {
        var result: [ObjectRef] = []
        var pending = (1..<library._casNode.object.refCount).map { library._casNode.object.ref(at: $0) }
        while let ref = pending.popLast() {
            guard let object = try? store.load(ref), object.dataCount > 0 || object.refCount > 2 else { continue }
            guard (try? Leaf(ref: ref, in: store)) == nil else { continue }
            result.append(ref)
            if object.dataCount > 0 {
                pending += (1..<object.refCount).map { object.ref(at: $0) }
            }
        }
        return result
    }
}
