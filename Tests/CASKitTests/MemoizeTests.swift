import CASKit
import Testing

@CASNode
struct Count {
    var value: Int
}

@Suite struct MemoizeTests {
    @Test func computesOncePerInput() throws {
        let store = CASStore.inMemory()
        let shape = Shape(name: "s", points: [Point(x: 1, y: 2), Point(x: 3, y: 4)], children: [], in: store)
        var calls = 0
        func count(_ shape: Shape) throws -> Count {
            try store.memoize("point-count-v1", input: shape) { shape in
                calls += 1
                return Count(value: shape.points.count, in: store)
            }
        }
        #expect(try count(shape).value == 2)
        #expect(try count(shape).value == 2)
        #expect(calls == 1)

        // An equal value built separately is the same key.
        let same = Shape(name: "s", points: [Point(x: 1, y: 2), Point(x: 3, y: 4)], children: [], in: store)
        #expect(try count(same).value == 2)
        #expect(calls == 1)

        // Any change is a different key.
        var changed = shape
        changed.points[1].y = 5
        #expect(try count(changed).value == 2)
        #expect(calls == 2)
    }

    @Test func resultsPersistInOnDiskStores() throws {
        let disk = try temporaryStore()
        let shape = Shape(name: "persisted", points: [Point(x: 0, y: 0)], children: [], in: disk)
        let first = try disk.memoize("point-count-v1", input: shape) { Count(value: $0.points.count) }
        var called = false
        let second = try disk.memoize("point-count-v1", input: shape) { (shape: Shape) -> Count in
            called = true
            return Count(value: shape.points.count)
        }
        #expect(first == second)
        #expect(!called)
    }

    @Test func memoizesByInputIDs() throws {
        let store = CASStore.inMemory()
        let declaration = CASID.hashBuiltinObject(data: Array("func f()".utf8))
        let dependency = CASID.hashBuiltinObject(data: Array("struct S".utf8))
        var calls = 0
        func check(_ inputs: [CASID]) throws -> Count {
            try store.memoize("typecheck-v1", inputs: inputs) {
                calls += 1
                return Count(value: inputs.count, in: store)
            }
        }
        #expect(try check([declaration, dependency]).value == 2)
        #expect(try check([declaration, dependency]).value == 2)
        #expect(calls == 1)
        // Any changed input, or another order, is another key.
        _ = try check([declaration, CASID.hashBuiltinObject(data: Array("struct T".utf8))])
        _ = try check([dependency, declaration])
        #expect(calls == 3)
        // Inputs of another hash schema are fine too.
        _ = try check([CASID(schema: CASHashSchema(identifier: "other"), bytes: [UInt8](repeating: 1, count: 65))])
        #expect(calls == 4)
    }
}
