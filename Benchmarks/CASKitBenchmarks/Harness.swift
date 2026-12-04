import CASKit
import Foundation

#if canImport(Darwin)
import Darwin
#endif

// MARK: - Time

struct Timing {
    var samples: [Duration]

    var median: Duration { samples.sorted()[samples.count / 2] }
    var min: Duration { samples.min()! }
}

/// Runs `body` once to warm up, then `iterations` times.
func measure(iterations: Int, _ body: () throws -> Void) rethrows -> Timing {
    try measure(iterations: iterations, setup: {}, body: body)
}

/// Runs `setup` then `body`, once to warm up and then `iterations` times;
/// only `body` is timed.
func measure(iterations: Int, setup: () throws -> Void, body: () throws -> Void) rethrows -> Timing {
    let clock = ContinuousClock()
    try setup()
    try body()
    var samples: [Duration] = []
    for _ in 0..<iterations {
        try setup()
        samples.append(try clock.measure(body))
    }
    return Timing(samples: samples)
}

/// Keeps a value alive and opaque to the optimizer.
@inline(never)
func blackHole<T>(_ value: T) {
    withExtendedLifetime(value) {}
}

// MARK: - Memory

/// The bytes the process has allocated with malloc and not freed.
func mallocBytesInUse() -> Int {
    #if canImport(Darwin)
    var statistics = malloc_statistics_t()
    malloc_zone_statistics(nil, &statistics)
    return Int(statistics.size_in_use)
    #else
    return Int(mallinfo2().uordblks)
    #endif
}

/// The memory a value built by `build` keeps allocated.
func retainedBytes<T>(_ build: () throws -> T) rethrows -> (value: T, bytes: Int) {
    let before = mallocBytesInUse()
    let value = try build()
    let after = mallocBytesInUse()
    return (value, after - before)
}

// MARK: - Disk

struct DiskUsage {
    /// The sum of file sizes.
    var logical: Int
    /// The blocks actually allocated: the database files are sparse.
    var allocated: Int
}

func diskUsage(of directory: URL) throws -> DiskUsage {
    var usage = DiskUsage(logical: 0, allocated: 0)
    let keys: [URLResourceKey] = [.fileSizeKey, .totalFileAllocatedSizeKey, .isRegularFileKey]
    guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
        return usage
    }
    for case let url as URL in walker {
        let values = try url.resourceValues(forKeys: Set(keys))
        guard values.isRegularFile == true else { continue }
        usage.logical += values.fileSize ?? 0
        usage.allocated += values.totalFileAllocatedSize ?? 0
    }
    return usage
}

func makeTemporaryDirectory(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "CASKitBenchmarks-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - CAS graph

/// The unique objects reachable from a root: what the value costs in a CAS.
struct GraphSize {
    var objects = 0
    var dataBytes = 0
    var refs = 0

    /// Bytes of digests needed to name every ref, as a content hash covers them.
    var refDigestBytes: Int { refs * BLAKE3.byteCount }

    init(root: ObjectRef, in store: CASStore) throws {
        var seen: Set<ObjectRef> = [root]
        var pending = [root]
        while let ref = pending.popLast() {
            guard let object = try store.load(ref) else { continue }
            objects += 1
            dataBytes += object.dataCount
            refs += object.refCount
            for child in object.refs where seen.insert(child).inserted {
                pending.append(child)
            }
        }
    }

    /// The objects reachable from `root` that aren't reachable from `base`.
    static func added(root: ObjectRef, base: ObjectRef, in store: CASStore) throws -> GraphSize {
        var seen: Set<ObjectRef> = []
        var pending = [base]
        while let ref = pending.popLast() {
            guard seen.insert(ref).inserted, let object = try store.load(ref) else { continue }
            pending.append(contentsOf: object.refs)
        }
        var size = GraphSize()
        pending = [root]
        while let ref = pending.popLast() {
            guard seen.insert(ref).inserted, let object = try store.load(ref) else { continue }
            size.objects += 1
            size.dataBytes += object.dataCount
            size.refs += object.refCount
            pending.append(contentsOf: object.refs)
        }
        return size
    }

    private init() {}
}

// MARK: - Formatting

func format(_ duration: Duration) -> String {
    let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
    switch seconds {
    case ..<1e-6: return String(format: "%.0f ns", seconds * 1e9)
    case ..<1e-3: return String(format: "%.1f µs", seconds * 1e6)
    case ..<1: return String(format: "%.2f ms", seconds * 1e3)
    default: return String(format: "%.2f s", seconds)
    }
}

func format(bytes: Int) -> String {
    let value = Double(bytes)
    switch abs(value) {
    case ..<1024: return "\(bytes) B"
    case ..<(1024 * 1024): return String(format: "%.1f KiB", value / 1024)
    case ..<(1024 * 1024 * 1024): return String(format: "%.2f MiB", value / 1024 / 1024)
    default: return String(format: "%.2f GiB", value / 1024 / 1024 / 1024)
    }
}

func ratio(_ lhs: Duration, _ rhs: Duration) -> String {
    let l = Double(lhs.components.seconds) + Double(lhs.components.attoseconds) * 1e-18
    let r = Double(rhs.components.seconds) + Double(rhs.components.attoseconds) * 1e-18
    return ratio(l, r)
}

func ratio(_ lhs: Double, _ rhs: Double) -> String {
    guard rhs > 0 else { return "—" }
    let value = lhs / rhs
    return value >= 10 ? String(format: "%.0f×", value) : String(format: "%.2f×", value)
}

/// A markdown table.
struct Table {
    let header: [String]
    var rows: [[String]] = []

    init(_ header: String...) {
        self.header = header
    }

    mutating func add(_ row: String...) {
        rows.append(row)
    }

    func render() -> String {
        let widths = header.indices.map { column in
            ([header[column]] + rows.map { $0[column] }).map(\.count).max()!
        }
        func line(_ cells: [String]) -> String {
            "| "
                + cells.enumerated().map { $1.padding(toLength: widths[$0], withPad: " ", startingAt: 0) }
                .joined(separator: " | ") + " |"
        }
        return
            ([line(header), "|" + widths.map { String(repeating: "-", count: $0 + 2) }.joined(separator: "|") + "|"]
            + rows.map(line)).joined(separator: "\n")
    }
}
