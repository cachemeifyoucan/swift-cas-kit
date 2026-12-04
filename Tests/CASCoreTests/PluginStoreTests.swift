import CASCore
import Foundation
import Testing

/// Tests against a CAS plugin, enabled by setting `CASKIT_TEST_CAS_PLUGIN` to
/// the path of a dynamic library implementing the LLVM CAS plugin API, for
/// example `libToolchainCASPlugin.dylib` from swift-toolchain-cas-plugin.
@Suite(.enabled(if: PluginStore.path != nil, "set CASKIT_TEST_CAS_PLUGIN to a CAS plugin to run"))
struct PluginStoreTests {
    @Test func storeAndLoad() throws {
        let cas = try PluginStore.make()
        let leaf = try cas.store(data: Array("leaf".utf8))
        let node = try cas.store(data: Array("node".utf8), refs: [leaf])
        let object = try #require(try cas.load(node))
        #expect(object.data == Array("node".utf8))
        #expect(Array(object.refs) == [leaf])
        #expect(try cas.store(data: Array("leaf".utf8)) == leaf)
        #expect(cas.ref(for: cas.id(of: node)) == node)
    }

    @Test func usesItsOwnHashSchema() throws {
        let cas = try PluginStore.make()
        #expect(cas.hashSchema != .builtin)
        let id = cas.id(of: try cas.store(data: Array("leaf".utf8)))
        #expect(id.schema == cas.hashSchema)
        #expect(id != CASID.hashBuiltinObject(data: Array("leaf".utf8)))
    }

    @Test func cannotHashWithoutStoring() throws {
        let cas = try PluginStore.make()
        #expect(throws: CASError.self) { try cas.hashObject(data: Array("leaf".utf8)) }
    }

    @Test func printAndParse() throws {
        let cas = try PluginStore.make()
        let id = cas.id(of: try cas.store(data: Array("leaf".utf8)))
        let printed = try cas.printID(id)
        #expect(try cas.parseID(printed) == id)
        #expect(throws: CASError.self) { try cas.printID(CASID.hashBuiltinObject(data: [1])) }
    }

    /// Importing re-hashes with the destination's schema, so a graph survives
    /// a trip through a store with another hash function unchanged.
    @Test func importRoundTripsThroughAnotherSchema() throws {
        let memory = CASStore.inMemory()
        let plugin = try PluginStore.make()
        let a = try memory.store(data: Array("a".utf8))
        let root = try memory.store(data: Array("root".utf8), refs: [a, a])

        let inPlugin = try plugin.importObject(root, from: memory)
        #expect(plugin.id(of: inPlugin).schema == plugin.hashSchema)
        let object = try #require(try plugin.load(inPlugin))
        #expect(object.data == Array("root".utf8))
        #expect(object.refs.count == 2)

        let back = CASStore.inMemory()
        let backRef = try back.importObject(inPlugin, from: plugin)
        #expect(back.id(of: backRef) == memory.id(of: root))
    }

    @Test func actionCache() throws {
        let cas = try PluginStore.make()
        let key = cas.id(of: try cas.store(data: Array("key".utf8)))
        let value = cas.id(of: try cas.store(data: Array("value".utf8)))
        #expect(try cas.cachedValue(forKey: key) == nil)
        try cas.cacheValue(value, forKey: key)
        #expect(try cas.cachedValue(forKey: key) == value)
    }
}

@Suite struct PluginLoadingTests {
    @Test func loadingAMissingPluginFails() {
        #expect(throws: CASError.self) {
            try CASStore.plugin(path: "/nonexistent/libplugin.dylib", onDiskPath: TemporaryDirectory.make().path)
        }
    }
}

enum PluginStore {
    static var path: String? {
        ProcessInfo.processInfo.environment["CASKIT_TEST_CAS_PLUGIN"]
    }

    static func make() throws -> CASStore {
        try CASStore.plugin(path: try #require(path), onDiskPath: TemporaryDirectory.make().path)
    }
}
