// Measures what CASKit costs, against plain Codable structs.
//
//     swift run -c release CASKitBenchmarks [--functions N] [--statements N]
//         [--depth N] [--shared FRACTION] [--iterations N]

import CASKit
import Foundation

// MARK: - Options

var shape = WorkloadShape(functions: 1000, statementsPerFunction: 8, expressionDepth: 3, sharedStatementFraction: 0.1)
var iterations = 5
var profile: String?
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    guard let value = arguments.popFirst() else {
        fatalError("missing value for \(argument)")
    }
    switch argument {
    case "--functions": shape.functions = Int(value)!
    case "--statements": shape.statementsPerFunction = Int(value)!
    case "--depth": shape.expressionDepth = Int(value)!
    case "--shared": shape.sharedStatementFraction = Double(value)!
    case "--iterations": iterations = Int(value)!
    case "--profile": profile = value
    default: fatalError("unknown option \(argument)")
    }
}

#if DEBUG
print("warning: this is a debug build; run with `swift run -c release CASKitBenchmarks`\n")
#endif

var generator = Generator()
let spec = generator.file(shape)
let expectedStatistics = TokenStatistics(spec)
let statementCount = shape.functions * shape.statementsPerFunction

// `--profile build|read` loops one operation, for a sampling profiler.
if let profile {
    let store = CASStore.inMemory()
    let value = CASStore.$current.withValue(store) { spec.cas }
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
        switch profile {
        case "build": CASStore.$current.withValue(store) { blackHole(spec.cas) }
        case "read": blackHole(TokenStatistics(value))
        default: fatalError("unknown profile \(profile)")
        }
    }
    exit(0)
}

let jsonEncoder = JSONEncoder()
jsonEncoder.outputFormatting = [.sortedKeys]
let plistEncoder = PropertyListEncoder()
plistEncoder.outputFormat = .binary

/// Rows of the report.
var timeTable = Table("Operation", "Plain Codable", "CASKit", "CASKit / plain")
var spaceTable = Table("Representation", "Plain Codable", "CASKit")
var notes: [String] = []

// MARK: - Build

let plainBuild = measure(iterations: iterations) { blackHole(spec.copy) }
var coldStores: [CASStore] = []
let casBuild = measure(
    iterations: iterations,
    setup: { coldStores.append(.inMemory()) },
    body: { CASStore.$current.withValue(coldStores.last!) { blackHole(spec.cas) } }
)
coldStores.removeAll()
let warmStore = CASStore.inMemory()
let casValue = CASStore.$current.withValue(warmStore) { spec.cas }
let casRebuild = measure(iterations: iterations) {
    CASStore.$current.withValue(warmStore) { blackHole(spec.cas) }
}
timeTable.add(
    "Build the tree",
    format(plainBuild.median),
    format(casBuild.median),
    ratio(casBuild.median, plainBuild.median)
)
timeTable.add("Build it again (all objects exist)", "—", format(casRebuild.median), "")

// MARK: - Memory

let plainMemory = retainedBytes { spec.copy }
let casMemory = retainedBytes { () -> File in
    let store = CASStore.inMemory()
    return CASStore.$current.withValue(store) { spec.cas }
}
let graph = try GraphSize(root: casMemory.value.casRef, in: casMemory.value.casStore)
spaceTable.add(
    "In memory (malloc bytes in use)",
    "\(format(bytes: plainMemory.bytes)) (\(plainMemory.bytes) B)",
    "\(format(bytes: casMemory.bytes)) (\(casMemory.bytes) B)"
)

// MARK: - Read

let plainValue = plainMemory.value
let plainTraverse = measure(iterations: iterations) {
    precondition(TokenStatistics(plainValue) == expectedStatistics)
}
let casTraverse = measure(iterations: iterations) {
    precondition(TokenStatistics(casValue) == expectedStatistics)
}
timeTable.add(
    "Read every token",
    format(plainTraverse.median),
    format(casTraverse.median),
    ratio(casTraverse.median, plainTraverse.median)
)
let casTraverseViews = measure(iterations: iterations) {
    precondition(TokenStatistics(views: casValue) == expectedStatistics)
}
timeTable.add(
    "Read every token, `$` string views",
    format(plainTraverse.median),
    format(casTraverseViews.median),
    ratio(casTraverseViews.median, plainTraverse.median)
)

// MARK: - Cache key

let jsonKey = try measure(iterations: iterations) {
    blackHole(BLAKE3.hash(try jsonEncoder.encode(plainValue)))
}
let plistKey = try measure(iterations: iterations) {
    blackHole(BLAKE3.hash(try plistEncoder.encode(plainValue)))
}
let binaryKey = measure(iterations: iterations) {
    blackHole(BLAKE3.hash(plainValue.binaryEncoded))
}
let casKey = measure(iterations: iterations) { blackHole(casValue.casID) }
timeTable.add(
    "Cache key (hand-written binary + BLAKE3)",
    format(binaryKey.median),
    format(casKey.median),
    ratio(casKey.median, binaryKey.median)
)
timeTable.add(
    "Cache key (JSON + BLAKE3)",
    format(jsonKey.median),
    format(casKey.median),
    ratio(casKey.median, jsonKey.median)
)
timeTable.add(
    "Cache key (binary plist + BLAKE3)",
    format(plistKey.median),
    format(casKey.median),
    ratio(casKey.median, plistKey.median)
)
let plainBuildAndKey = plainBuild.median + binaryKey.median
timeTable.add(
    "Build + cache key",
    format(plainBuildAndKey) + " (binary)",
    format(casBuild.median),
    ratio(casBuild.median, plainBuildAndKey)
)

// MARK: - Equality

let plainOther = spec.copy
let plainEquality = measure(iterations: iterations) { precondition(plainValue == plainOther) }
let casSameStore = CASStore.$current.withValue(warmStore) { spec.cas }
let casEquality = measure(iterations: iterations) { precondition(casValue == casSameStore) }
let casOtherStore = CASStore.$current.withValue(CASStore.inMemory()) { spec.cas }
let casEqualityAcrossStores = measure(iterations: iterations) { precondition(casValue == casOtherStore) }
timeTable.add(
    "Compare two equal trees",
    format(plainEquality.median),
    format(casEquality.median),
    ratio(casEquality.median, plainEquality.median)
)
timeTable.add(
    "Compare two equal trees, other store",
    format(plainEquality.median),
    format(casEqualityAcrossStores.median),
    ratio(casEqualityAcrossStores.median, plainEquality.median)
)

// MARK: - Edit

let editIndex = shape.functions / 2
let plainEdit = try measure(iterations: iterations) {
    var edited = plainValue
    edited.functions[editIndex].name.text = "renamed"
    blackHole(BLAKE3.hash(try jsonEncoder.encode(edited)))
}
let plainEditBinary = measure(iterations: iterations) {
    var edited = plainValue
    edited.functions[editIndex].name.text = "renamed"
    blackHole(BLAKE3.hash(edited.binaryEncoded))
}
var casEdited = casValue
let casEdit = measure(iterations: iterations) {
    var edited = casValue
    edited.functions[editIndex].name.text = "renamed"
    blackHole(edited.casID)
    casEdited = edited
}
timeTable.add(
    "Rename one function + new cache key",
    format(plainEditBinary.median) + " (binary)",
    format(casEdit.median),
    ratio(casEdit.median, plainEditBinary.median)
)
let editGrowth = try GraphSize.added(root: casEdited.casRef, base: casValue.casRef, in: warmStore)
timeTable.add(
    "Rename one function + new cache key",
    format(plainEdit.median) + " (JSON)",
    format(casEdit.median),
    ratio(casEdit.median, plainEdit.median)
)

// MARK: - Persist

let jsonData = try jsonEncoder.encode(plainValue)
let plistData = try plistEncoder.encode(plainValue)
let fileDirectory = try makeTemporaryDirectory("files")
let jsonURL = fileDirectory.appending(path: "tree.json")
let plistURL = fileDirectory.appending(path: "tree.plist")
let jsonWrite = try measure(iterations: iterations) {
    try jsonEncoder.encode(plainValue).write(to: jsonURL)
}
let binaryData = plainValue.binaryEncoded
let binaryURL = fileDirectory.appending(path: "tree.bin")
let binaryWrite = try measure(iterations: iterations) {
    try Data(plainValue.binaryEncoded).write(to: binaryURL)
}
let plistWrite = try measure(iterations: iterations) {
    try plistEncoder.encode(plainValue).write(to: plistURL)
}

var exportDirectories: [URL] = []
var exportStores: [CASStore] = []
let casExport = try measure(
    iterations: iterations,
    setup: {
        let directory = try makeTemporaryDirectory("export")
        exportDirectories.append(directory)
        exportStores.append(try .onDisk(path: directory.path))
    },
    body: { blackHole(try casValue.exported(to: exportStores.last!)) }
)
let exportDirectory = exportDirectories.last!
let exportStore = exportStores.last!
exportStores.removeAll()

var buildDirectories: [URL] = []
var buildStores: [CASStore] = []
let casBuildOnDisk = try measure(
    iterations: iterations,
    setup: {
        let directory = try makeTemporaryDirectory("build")
        buildDirectories.append(directory)
        buildStores.append(try .onDisk(path: directory.path))
    },
    body: { CASStore.$current.withValue(buildStores.last!) { blackHole(spec.cas) } }
)
buildStores.removeAll()

timeTable.add(
    "Write to disk",
    format(jsonWrite.median) + " (JSON)",
    format(casExport.median) + " (export)",
    ratio(casExport.median, jsonWrite.median)
)
timeTable.add(
    "Write to disk",
    format(plistWrite.median) + " (plist)",
    format(casExport.median) + " (export)",
    ratio(casExport.median, plistWrite.median)
)
timeTable.add(
    "Write to disk",
    format(binaryWrite.median) + " (binary)",
    format(casExport.median) + " (export)",
    ratio(casExport.median, binaryWrite.median)
)
timeTable.add(
    "Build directly on disk",
    "—",
    format(casBuildOnDisk.median),
    ratio(casBuildOnDisk.median, plainBuild.median + binaryWrite.median) + " of build + binary write"
)

let exportUsage = try diskUsage(of: exportDirectory)
let exportStorage = try exportStore.storageSize() ?? 0

// Incremental: export the edited tree to the store that has the original.
let incrementalBefore = try exportStore.storageSize() ?? 0
let clock = ContinuousClock()
let casIncremental = try clock.measure { blackHole(try casEdited.exported(to: exportStore)) }
let incrementalGrowth = (try exportStore.storageSize() ?? 0) - incrementalBefore
timeTable.add(
    "Write the renamed tree to the same store",
    format(jsonWrite.median) + " (JSON)",
    format(casIncremental),
    ratio(casIncremental, jsonWrite.median)
)

// MARK: - Load

let jsonDecoder = JSONDecoder()
let plistDecoder = PropertyListDecoder()
let jsonLoad = try measure(iterations: iterations) {
    blackHole(try jsonDecoder.decode(PFile.self, from: Data(contentsOf: jsonURL)))
}
let plistLoad = try measure(iterations: iterations) {
    blackHole(try plistDecoder.decode(PFile.self, from: Data(contentsOf: plistURL)))
}
let binaryLoad = try measure(iterations: iterations) {
    blackHole(PFile(binary: [UInt8](try Data(contentsOf: binaryURL))))
}
let id = casValue.casID
let casOpenFull = try measure(iterations: iterations) {
    let store = try CASStore.onDisk(path: exportDirectory.path)
    blackHole(try File(casID: id, in: store))
}
let casOpenRoot = try measure(iterations: iterations) {
    let store = try CASStore.onDisk(path: exportDirectory.path)
    blackHole(try File(casID: id, in: store, validation: .rootOnly))
}
let jsonLoadTraverse = try measure(iterations: iterations) {
    let file = try jsonDecoder.decode(PFile.self, from: Data(contentsOf: jsonURL))
    precondition(TokenStatistics(file) == expectedStatistics)
}
let binaryLoadTraverse = try measure(iterations: iterations) {
    let file = PFile(binary: [UInt8](try Data(contentsOf: binaryURL)))
    precondition(TokenStatistics(file) == expectedStatistics)
}
let casOpenTraverse = try measure(iterations: iterations) {
    let store = try CASStore.onDisk(path: exportDirectory.path)
    let file = try File(casID: id, in: store, validation: .rootOnly)
    precondition(TokenStatistics(file) == expectedStatistics)
}
timeTable.add(
    "Load from disk, validated",
    format(jsonLoad.median) + " (JSON)",
    format(casOpenFull.median),
    ratio(casOpenFull.median, jsonLoad.median)
)
timeTable.add(
    "Load from disk, validated",
    format(plistLoad.median) + " (plist)",
    format(casOpenFull.median),
    ratio(casOpenFull.median, plistLoad.median)
)
timeTable.add(
    "Load from disk, validated",
    format(binaryLoad.median) + " (binary, unchecked)",
    format(casOpenFull.median),
    ratio(casOpenFull.median, binaryLoad.median)
)
timeTable.add(
    "Load from disk, trusted (root only)",
    format(jsonLoad.median) + " (JSON)",
    format(casOpenRoot.median),
    ratio(casOpenRoot.median, jsonLoad.median)
)
timeTable.add(
    "Load from disk + read every token",
    format(jsonLoadTraverse.median) + " (JSON)",
    format(casOpenTraverse.median),
    ratio(casOpenTraverse.median, jsonLoadTraverse.median)
)
timeTable.add(
    "Load from disk + read every token",
    format(binaryLoadTraverse.median) + " (binary)",
    format(casOpenTraverse.median),
    ratio(casOpenTraverse.median, binaryLoadTraverse.median)
)

// MARK: - Space

spaceTable.add(
    "Serialized",
    "\(format(bytes: jsonData.count)) JSON, \(format(bytes: plistData.count)) plist, \(format(bytes: binaryData.count)) binary",
    "\(format(bytes: graph.dataBytes)) data + \(graph.refs) refs in \(graph.objects) objects"
)
spaceTable.add("  … counting a digest per ref", "", format(bytes: graph.dataBytes + graph.refDigestBytes))
spaceTable.add(
    "On disk (store's own accounting)",
    format(bytes: jsonData.count) + " (JSON)",
    format(bytes: Int(exportStorage))
)
spaceTable.add(
    "On disk (allocated blocks)",
    format(bytes: jsonData.count) + " (JSON)",
    "\(format(bytes: exportUsage.allocated)) (files total \(format(bytes: exportUsage.logical)), sparse)"
)
spaceTable.add(
    "Growth after renaming one function",
    format(bytes: jsonData.count) + " (rewrite)",
    "\(editGrowth.objects) objects, \(format(bytes: editGrowth.dataBytes)) data; "
        + "\(format(bytes: Int(incrementalGrowth))) on disk"
)

// MARK: - Report

print("# CASKit benchmarks\n")
print("Workload: \(shape)")
print(
    "Tree: \(statementCount) statements, \(expectedStatistics.tokens) tokens, "
        + "\(format(bytes: expectedStatistics.bytes)) of token text"
)
print("Median of \(iterations) runs; a warm-up run is discarded.\n")
print("## Time\n")
print(timeTable.render())
print("\n## Space\n")
print(spaceTable.render())
print("\n## Per object\n")
let distinctStatements = Set(spec.functions.flatMap(\.body)).count
print(
    "- \(graph.objects) objects: 1 file, \(shape.functions) functions, \(distinctStatements) distinct statements "
        + "(of \(statementCount)), and 3 schemas"
)
print("- \(format(bytes: graph.dataBytes / max(graph.objects, 1))) of data per object on average")
print(
    "- Memory per object in the in-memory store: \(format(bytes: casMemory.bytes / max(graph.objects, 1))) "
        + "(data, refs, index, and allocator slack)"
)

for directory in [fileDirectory] + exportDirectories + buildDirectories {
    try? FileManager.default.removeItem(at: directory)
}
