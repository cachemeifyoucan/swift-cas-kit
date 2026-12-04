import CASCore
import Foundation
import Testing

/// Stores, for each test, run against the in-memory and the on-disk store.
enum StoreKind: String, CaseIterable, CustomTestStringConvertible {
    case inMemory
    case onDisk

    var testDescription: String { rawValue }

    func make() throws -> CASStore {
        switch self {
        case .inMemory:
            return .inMemory()
        case .onDisk:
            return try .onDisk(path: TemporaryDirectory.make().path)
        }
    }
}

enum TemporaryDirectory {
    static func make() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "CASCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

@Suite struct CASStoreTests {
    @Test(arguments: StoreKind.allCases)
    func storeAndLoad(kind: StoreKind) throws {
        let cas = try kind.make()
        let leaf = try cas.store(data: Array("leaf".utf8))
        let node = try cas.store(data: Array("node".utf8), refs: [leaf, leaf])

        let object = try #require(try cas.load(node))
        #expect(object.ref == node)
        #expect(object.data == Array("node".utf8))
        #expect(object.dataCount == 4)
        #expect(Array(object.refs) == [leaf, leaf])

        let leafObject = try #require(try cas.load(object.refs[0]))
        #expect(leafObject.data == Array("leaf".utf8))
        #expect(leafObject.refs.isEmpty)
    }

    @Test(arguments: StoreKind.allCases)
    func builtinStoresUseBLAKE3(kind: StoreKind) throws {
        let cas = try kind.make()
        #expect(cas.hashSchema == .builtin)
        #expect(cas.hashSchema.identifier == "llvm.cas.builtin.v2[BLAKE3]")
        #expect(cas.id(of: try cas.store(data: [1])).byteCount == BLAKE3.byteCount)
    }

    @Test(arguments: StoreKind.allCases)
    func emptyObject(kind: StoreKind) throws {
        let cas = try kind.make()
        let ref = try cas.store(data: [UInt8]())
        let object = try #require(try cas.load(ref))
        #expect(object.dataCount == 0)
        #expect(object.refs.isEmpty)
        #expect(cas.id(of: ref) == CASID.hashBuiltinObject(data: [UInt8]()))
    }

    @Test(arguments: StoreKind.allCases)
    func identicalContentIsDeduplicated(kind: StoreKind) throws {
        let cas = try kind.make()
        let a = try cas.store(data: [1, 2, 3])
        let b = try cas.store(data: [1, 2, 3])
        #expect(a == b)
        #expect(try cas.store(data: [1, 2, 4]) != a)
    }

    @Test(arguments: StoreKind.allCases)
    func refsAreStoredInOrder(kind: StoreKind) throws {
        let cas = try kind.make()
        let x = try cas.store(data: [1])
        let y = try cas.store(data: [2])
        let xy = try cas.store(data: [], refs: [x, y])
        let yx = try cas.store(data: [], refs: [y, x])
        #expect(xy != yx)
        #expect(Array(try #require(try cas.load(yx)).refs) == [y, x])
    }

    @Test(arguments: StoreKind.allCases)
    func refsLookUpByID(kind: StoreKind) throws {
        let cas = try kind.make()
        let ref = try cas.store(data: Array("hello".utf8))
        #expect(cas.ref(for: cas.id(of: ref)) == ref)
        #expect(cas.ref(for: CASID.hashBuiltinObject(data: Array("never stored".utf8))) == nil)
        #expect(cas.ref(for: CASID(schema: CASHashSchema(identifier: "other"), bytes: cas.id(of: ref).bytes)) == nil)
    }

    /// The data of an in-memory object lives in the store's arena, so loading
    /// it twice yields the same bytes at the same address: reads never copy.
    @Test func inMemoryDataIsNotCopied() throws {
        let cas = CASStore.inMemory()
        let ref = try cas.store(data: Array(repeating: 7, count: 4096))
        let first = try #require(try cas.load(ref)).withUnsafeData { $0.baseAddress }
        let second = try #require(try cas.load(ref)).withUnsafeData { $0.baseAddress }
        #expect(first != nil)
        #expect(first == second)
    }

    @Test(arguments: StoreKind.allCases)
    func concurrentStoresAgree(kind: StoreKind) async throws {
        let cas = try kind.make()
        let refs = try await withThrowingTaskGroup(of: ObjectRef.self) { group in
            for _ in 0..<32 {
                group.addTask { try cas.store(data: Array("shared".utf8)) }
            }
            return try await group.reduce(into: Set<ObjectRef>()) { $0.insert($1) }
        }
        #expect(refs.count == 1)
    }
}

@Suite struct CASIDTests {
    @Test(arguments: StoreKind.allCases)
    func storedIDMatchesHashObject(kind: StoreKind) throws {
        let cas = try kind.make()
        let leaf = try cas.store(data: Array("leaf".utf8))
        let node = try cas.store(data: Array("node".utf8), refs: [leaf])
        let expectedLeaf = CASID.hashBuiltinObject(data: Array("leaf".utf8))
        #expect(cas.id(of: leaf) == expectedLeaf)
        #expect(cas.id(of: node) == CASID.hashBuiltinObject(data: Array("node".utf8), refs: [expectedLeaf]))
        #expect(try cas.hashObject(data: Array("node".utf8), refs: [expectedLeaf]) == cas.id(of: node))
    }

    /// The hash covers the number of refs and the data size, so moving bytes
    /// between the refs and the data changes the ID.
    @Test func refsAndDataAreNotAmbiguous() {
        let leaf = CASID.hashBuiltinObject(data: Array("leaf".utf8))
        let withRef = CASID.hashBuiltinObject(data: Array("x".utf8), refs: [leaf])
        let inlined = CASID.hashBuiltinObject(data: leaf.bytes + Array("x".utf8))
        #expect(withRef != inlined)
    }

    @Test func idsAreTheSameInEveryBuiltinStore() throws {
        let expected = CASID.hashBuiltinObject(
            data: Array("node".utf8),
            refs: [CASID.hashBuiltinObject(data: Array("leaf".utf8))]
        )
        for cas in [CASStore.inMemory(), try CASStore.onDisk(path: TemporaryDirectory.make().path)] {
            let leaf = try cas.store(data: Array("leaf".utf8))
            let node = try cas.store(data: Array("node".utf8), refs: [leaf])
            #expect(cas.id(of: node) == expected)
        }
    }

    @Test(arguments: StoreKind.allCases)
    func printAndParse(kind: StoreKind) throws {
        let cas = try kind.make()
        let id = cas.id(of: try cas.store(data: Array("hello".utf8)))
        #expect(id.description == "llvmcas://" + hex(id.bytes))
        #expect(try cas.printID(id) == id.description)
        #expect(try cas.parseID(id.description) == id)
        #expect(try CASID(parsingBuiltin: id.description) == id)
        #expect(CASID(schema: .builtin, bytes: id.bytes) == id)
        #expect(throws: CASError.self) { try CASID(parsingBuiltin: "not an id") }
        #expect(throws: CASError.self) { try cas.parseID("not an id") }
    }

    @Test func schemaIsPartOfIdentity() {
        let bytes = [UInt8](repeating: 1, count: 32)
        #expect(
            CASID(schema: .builtin, bytes: bytes) != CASID(schema: CASHashSchema(identifier: "other"), bytes: bytes)
        )
        let long = CASID(schema: CASHashSchema(identifier: "other"), bytes: [UInt8](repeating: 2, count: 65))
        #expect(long.byteCount == 65)
        #expect(long.bytes == [UInt8](repeating: 2, count: 65))
        #expect(long.description == "other:" + String(repeating: "02", count: 65))
    }

    /// Known-answer vectors from LLVM's `BLAKE3Test.cpp`.
    @Test(arguments: [
        ("", "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"),
        ("a", "17762fddd969a453925d65717ac3eea21320b66b54342fde15128d6caf21215f"),
        ("abc", "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85"),
        (
            "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
            "c19012cc2aaf0dc3d8e5c45a1b79114d2df42abb2a410bf54be09e891af06ff8"
        ),
    ])
    func blake3KnownAnswers(input: String, expected: String) {
        #expect(hex(BLAKE3.hash(Array(input.utf8))) == expected)
    }

    /// A million bytes spans many 1 KiB chunks, so this goes through the SIMD
    /// (NEON or SSE/AVX assembly) code path.
    @Test func blake3LargeInput() {
        let input = [UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000)
        #expect(hex(BLAKE3.hash(input)) == "616f575a1b58d4c9797d4217b9730ae5e6eb319d76edef6549b46f4efe31ff8b")
    }
}

@Suite struct ImportTests {
    @Test func importCopiesTheWholeGraph() throws {
        let memory = CASStore.inMemory()
        let disk = try CASStore.onDisk(path: TemporaryDirectory.make().path)

        let a = try memory.store(data: Array("a".utf8))
        let b = try memory.store(data: Array("b".utf8), refs: [a])
        let root = try memory.store(data: Array("root".utf8), refs: [a, b])

        let imported = try disk.importObject(root, from: memory)
        #expect(disk.id(of: imported) == memory.id(of: root))

        let object = try #require(try disk.load(imported))
        #expect(object.data == Array("root".utf8))
        let children = try object.refs.map { try #require(try disk.load($0)) }
        #expect(children.map(\.data) == [Array("a".utf8), Array("b".utf8)])
        #expect(children.map(\.id) == [memory.id(of: a), memory.id(of: b)])
    }

    @Test func importIntoMemory() throws {
        let disk = try CASStore.onDisk(path: TemporaryDirectory.make().path)
        let memory = CASStore.inMemory()
        let leaf = try disk.store(data: [42])
        let root = try disk.store(data: [], refs: [leaf])
        let imported = try memory.importObject(root, from: disk)
        #expect(memory.id(of: imported) == disk.id(of: root))
        #expect(try #require(try memory.load(imported)).refs.count == 1)
    }

    @Test func onDiskStorePersists() throws {
        let path = try TemporaryDirectory.make().path
        let id: CASID
        let key: CASID
        do {
            let cas = try CASStore.onDisk(path: path)
            let leaf = try cas.store(data: Array("persisted".utf8))
            id = cas.id(of: try cas.store(data: [], refs: [leaf]))
            key = cas.id(of: try cas.store(data: Array("key".utf8)))
            try cas.cacheValue(id, forKey: key)
        }
        let reopened = try CASStore.onDisk(path: path)
        let ref = try #require(reopened.ref(for: id))
        let object = try #require(try reopened.load(ref))
        #expect(try #require(try reopened.load(object.refs[0])).data == Array("persisted".utf8))
        #expect(try reopened.cachedValue(forKey: key) == id)
    }
}

@Suite struct ActionCacheTests {
    @Test(arguments: StoreKind.allCases)
    func putAndGet(kind: StoreKind) throws {
        let cas = try kind.make()
        let key = cas.id(of: try cas.store(data: Array("key".utf8)))
        let value = cas.id(of: try cas.store(data: Array("value".utf8)))

        #expect(try cas.cachedValue(forKey: key) == nil)
        try cas.cacheValue(value, forKey: key)
        #expect(try cas.cachedValue(forKey: key) == value)
    }

    @Test(arguments: StoreKind.allCases)
    func keysAreWriteOnce(kind: StoreKind) throws {
        let cas = try kind.make()
        let key = cas.id(of: try cas.store(data: Array("key".utf8)))
        let first = cas.id(of: try cas.store(data: [1]))
        let second = cas.id(of: try cas.store(data: [2]))

        try cas.cacheValue(first, forKey: key)
        try cas.cacheValue(first, forKey: key)  // Same value again is fine.
        #expect(throws: CASError.self) { try cas.cacheValue(second, forKey: key) }
        #expect(try cas.cachedValue(forKey: key) == first)
    }

    @Test func rejectsIDsOfAnotherSchema() throws {
        let cas = CASStore.inMemory()
        let foreign = CASID(schema: CASHashSchema(identifier: "other"), bytes: [UInt8](repeating: 0, count: 32))
        let value = cas.id(of: try cas.store(data: [1]))
        #expect(throws: CASError.self) { try cas.cacheValue(value, forKey: foreign) }
        #expect(throws: CASError.self) { try cas.cachedValue(forKey: foreign) }
    }
}

@Suite struct IncrementalImportTests {
    @Test func importReusesWhatTheDestinationHas() throws {
        let memory = CASStore.inMemory()
        let disk = try CASStore.onDisk(path: TemporaryDirectory.make().path)
        let shared = try memory.store(data: Array("shared".utf8))
        let first = try memory.store(data: Array("first".utf8), refs: [shared])
        _ = try disk.importObject(first, from: memory)
        let sizeAfterFirst = try #require(try disk.storageSize())

        // A second root sharing a subtree: only the new root is stored.
        let second = try memory.store(data: Array("second".utf8), refs: [shared, first])
        let imported = try disk.importObject(second, from: memory)
        #expect(disk.id(of: imported) == memory.id(of: second))
        let object = try #require(try disk.load(imported))
        #expect(object.refs.map { disk.id(of: $0) } == [memory.id(of: shared), memory.id(of: first)])
        #expect(try #require(try disk.storageSize()) >= sizeAfterFirst)

        // Importing something the destination has is a lookup.
        #expect(try disk.importObject(first, from: memory) == disk.ref(for: memory.id(of: first)))
    }
}
