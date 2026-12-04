//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
//
// Adapted from the `import-llvm` plugin of swift-toolchain-cas-plugin.
//
//===----------------------------------------------------------------------===//

import Foundation
import PackagePlugin

/// Imports the subset of llvm-project used by `CASKit_LLVMSupport` and
/// `CASKit_LLVMCAS` (the builtin in-memory and on-disk CAS, the action caches,
/// and BLAKE3), then applies `ThirdParty/LLVMCAS/llvm-patch.diff`.
@main
struct ImportLLVM: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) throws {
        let options = try Options(arguments: arguments)
        if options.showHelp {
            print(Options.usage)
            return
        }

        let importer = Importer(
            llvmRoot: options.llvmProject,
            packageRoot: context.package.directoryURL,
            patchTool: try context.tool(named: "patch").url
        )
        try importer.run()

        if let branch = options.branch {
            print("\nimported from branch '\(branch)'")
        }
        print(
            """

            Review the diff before committing: the imported copies are modified to
            reduce the dependency surface area, so any new diffs should be added to
            ThirdParty/LLVMCAS/llvm-patch.diff.
            """
        )
    }
}

private struct Options {
    var llvmProject: URL
    var branch: String?
    var showHelp = false

    static let usage = """
        USAGE: swift package --allow-writing-to-package-directory import-llvm \
        <llvm-project-path> [--branch <name>]

        ARGUMENTS:
          <llvm-project-path>     Path to an llvm-project checkout to import from.

        OPTIONS:
          --branch <name>         The llvm-project branch being imported, recorded
                                  in this command's output for provenance.
          -h, --help              Show this message.

        If the plugin sandbox blocks the `patch` invocation, re-run with
        `--disable-sandbox`.
        """

    init(arguments: [String]) throws {
        var positional: [String] = []
        var branch: String?
        var showHelp = false

        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            switch argument {
            case "-h", "--help":
                showHelp = true
            case "--branch", "-branch":
                index += 1
                guard index < arguments.endIndex else {
                    throw PluginError("missing value for '\(argument)'")
                }
                branch = arguments[index]
            default:
                guard !argument.hasPrefix("-") else {
                    throw PluginError("unknown option '\(argument)'\n\n\(Self.usage)")
                }
                positional.append(argument)
            }
            index += 1
        }

        if showHelp {
            self.llvmProject = URL(fileURLWithPath: ".")
            self.branch = nil
            self.showHelp = true
            return
        }

        guard positional.count == 1 else {
            throw PluginError(
                positional.isEmpty
                    ? "expected an llvm-project source path\n\n\(Self.usage)"
                    : "expected a single llvm-project source path, got \(positional.count)"
            )
        }

        let root = URL(fileURLWithPath: positional[0]).standardizedFileURL
        guard FileManager.default.fileExists(atPath: root.appending(path: "llvm").path) else {
            throw PluginError("'\(root.path)' does not look like an llvm-project checkout")
        }
        self.llvmProject = root
        self.branch = branch
    }
}

struct PluginError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private enum Imports {
    /// ADT types.
    static let adt: [String] = [
        "ADL", "AllocatorList", "EpochTracker", "FloatingPointMode", "FunctionExtras",
        "Hashing", "iterator", "iterator_range", "None", "Optional",
        "ScopeExit", "STLExtras", "STLForwardCompat", "STLFunctionalExtras", "StringExtras",
        "TrieHashIndexGenerator",

        // ADT basic data structures.
        "APFloat", "APInt", "APSInt", "ArrayRef",
        "bit", "BitmaskEnum", "BitVector",
        "ilist_base", "ilist_iterator", "ilist_node", "ilist_node_base",
        "ilist_node_options", "IntrusiveRefCntPtr", "LazyAtomicPointer",
        "PointerIntPair", "PointerUnion", "simple_ilist", "StringRef", "StringSwitch", "Twine",

        // ADT mapping structures.
        "DenseMap", "DenseMapInfo", "DenseSet", "FoldingSet", "Sequence", "StringMap",
        "StringMapEntry", "StringSet", "TrieRawHashMap",

        // ADT "Small" structures.
        "SmallPtrSet", "SmallString", "SmallVector",

        // ADT algorithms.
        "edit_distance",
    ]

    /// Support types and infrastructure.
    static let support: [String] = [
        "ABIBreak", "Alignment", "AlignOf", "Allocator", "AllocatorBase", "AutoConvert",
        "Base64", "BLAKE3",
        "Casting", "CBindingWrapping", "circular_raw_ostream", "CommandLine", "Compiler",
        "DataTypes", "Duration", "DynamicLibrary",
        "Endian", "Errc", "Errno", "Error", "ErrorHandling", "ErrorOr", "ExitCodes",
        "ExtensibleRTTI",
        "FileSystem", "FileSystem/UniqueID", "Format", "float128",
        "ManagedStatic", "MathExtras", "MemoryBuffer", "MemoryBufferRef", "Mutex",
        "PointerLikeTypeTraits",
        "raw_ostream", "SaveAndRestore", "SwapByteOrder",
        "ThreadSafeAllocator", "TrailingObjects",
        "type_traits", "thread", "Threading", "ThreadPool", "TypeSize",
        "Unix", "Windows/WindowsSupport", "WindowsError",
        "xxhash",

        // Stuff we don't want, but have to pull in.
        "Chrono", "ConvertUTF", "ConvertUTFWrapper", "CrashRecoveryContext", "Debug",
        "DebugOptions", "DJB",
        "ExponentialBackoff",
        "FileUtilities", "FormatCommon", "FormatProviders", "FormatVariadic",
        "FormatVariadicDetails",
        "IOSandbox",
        "Jobserver",
        "Locale", "MD5", "MemAlloc", "NativeFormatting",
        "Path", "PerThreadBumpPtrAllocator", "Process", "Program",
        "ReverseIteration", "RWMutex",
        "Signals", "SmallVectorMemoryBuffer", "SMLoc", "SourceMgr", "StringSaver",
        "Unicode", "UnicodeCaseFold", "UnicodeCharRanges",
        "VersionTuple", "VirtualCachedDirectoryEntry", "VirtualFileSystem", "VirtualFileSystemFwd",
        "WithColor",
        "YAMLParser",
    ]

    /// Dependencies from llvm-c needed by Support.
    static let c: [String] = [
        "blake3", "Types", "DataTypes", "Error", "ErrorHandling", "ExternC", "Support",
        "Visibility",
        "CAS/PluginAPI_functions", "CAS/PluginAPI_types",
    ]

    static let cas: [String] = [
        // The ObjectStore/ActionCache interfaces and the builtin (BLAKE3) CAS,
        // in-memory and on-disk.
        "ActionCache", "ActionCaches",
        "BuiltinCAS", "BuiltinCASContext", "BuiltinObjectHasher", "BuiltinUnifiedCASDatabases",
        "CASID", "CASReference",
        "InMemoryCAS", "ObjectStore", "OnDiskCAS",

        // CAS implementations loaded from a plugin that implements the C API in
        // llvm-c/CAS/PluginAPI_functions.h.
        "PluginAPI", "PluginAPI_functions.def", "PluginCAS",

        // The on-disk databases.
        "DatabaseFile",
        "FileOffset",
        "MappedFileRegionArena",
        "OnDiskCommon", "OnDiskCASLogger", "OnDiskDataAllocator", "OnDiskGraphDB",
        "OnDiskKeyValueDB", "OnDiskTrieRawHashMap",
        "ValidationResult",
        "UnifiedOnDiskCache",
    ]

    /// Files copied from `llvm/lib/Support/BLAKE3`. The x86 intrinsics sources
    /// (`blake3_sse2.c`, ...) are left out because they need per-file `-m`
    /// flags, which SwiftPM cannot express; the Unix assembly versions are
    /// used instead (they are guarded by `#if defined(__x86_64__)`). Windows
    /// assembly is not imported.
    static let blake3: [String] = [
        "LICENSE", "README.md",
        "blake3.c", "blake3_dispatch.c", "blake3_impl.h", "blake3_neon.c", "blake3_portable.c",
        "llvm_blake3_prefix.h",
        "blake3_sse2_x86-64_unix.S", "blake3_sse41_x86-64_unix.S",
        "blake3_avx2_x86-64_unix.S", "blake3_avx512_x86-64_unix.S",
    ]

    /// Source files to exclude.
    static let supportSourceExcludes: Set<String> = []

    /// Targets whose `include/` directory is a symlink farm over the shared
    /// `include/` tree.
    static let symlinkFarmTargets = ["LLVMCAS", "LLVMSupport"]
}

private struct Importer {
    let llvmRoot: URL
    let packageRoot: URL
    let patchTool: URL

    private var fm: FileManager { .default }

    private var vendorDir: URL { packageRoot.appending(path: "ThirdParty/LLVMCAS") }
    private var includeDir: URL { vendorDir.appending(path: "include") }
    private var importDataDir: URL { vendorDir.appending(path: "import-llvm.d") }
    private var blake3Dir: URL { vendorDir.appending(path: "lib/LLVMSupport/BLAKE3") }

    private let prefixInclude = "#include \"llvm/Config/caskit-prefix.h\"\n"

    func run() throws {
        print("note: importing from \(llvmRoot.path) to \(packageRoot.path)")

        for name in Imports.adt {
            var found = try importHeader(dir: "ADT", name: "\(name).h")
            if !Imports.supportSourceExcludes.contains(name) {
                found = try importSource(dir: "Support", name: "\(name).c") || found
                found = try importSource(dir: "Support", name: "\(name).cpp") || found
            }
            try verify(name, component: "ADT", found: found)
        }

        for name in Imports.support {
            if name.hasSuffix(".def") {
                let found = try importHeader(dir: "Support", name: name)
                try verify(name, component: "Support", found: found)
                continue
            }
            var found = try importHeader(dir: "Support", name: "\(name).h")
            if !Imports.supportSourceExcludes.contains(name) {
                for candidate in [
                    "\(name).c", "\(name).cpp", "\(name).h", "\(name).inc",
                    "Unix/\(name).h", "Unix/\(name).inc",
                    "Windows/\(name).h", "Windows/\(name).inc",
                ] {
                    found = try importSource(dir: "Support", name: candidate) || found
                }
            }
            try verify(name, component: "Support", found: found)
        }

        print("\nCopying BLAKE3")
        for name in Imports.blake3 {
            let found = try importSource(dir: "Support", name: "BLAKE3/\(name)")
            try verify(name, component: "Support/BLAKE3", found: found)
        }

        for name in Imports.cas {
            if name.hasSuffix(".def") {
                let found = try importSource(dir: "CAS", name: name)
                try verify(name, component: "CAS", found: found)
                continue
            }
            var found = try importHeader(dir: "CAS", name: "\(name).h")
            found = try importSource(dir: "CAS", name: "\(name).cpp") || found
            found = try importSource(dir: "CAS", name: "\(name).h") || found
            try verify(name, component: "CAS", found: found)
        }

        for name in Imports.c {
            let found = try importCHeader(name: "\(name).h")
            try verify(name, component: "llvm-c", found: found)
        }

        print("\nCopying LICENSE.TXT")
        try copy(
            from: llvmRoot.appending(path: "llvm/LICENSE.TXT"),
            to: vendorDir.appending(path: "LICENSE.TXT")
        )

        print("\nAdding prefix header includes")
        for base in [
            includeDir.appending(path: "llvm"),
            includeDir.appending(path: "llvm-c"),
            vendorDir.appending(path: "lib/LLVMSupport"),
        ] {
            try addPrefixHeaders(under: base)
        }

        print("\nRenaming BLAKE3 C symbols")
        try renameBLAKE3Symbols()

        print("\nCopying Demangle.h")
        try copy(
            from: importDataDir.appending(path: "include/Demangle/Demangle.h"),
            to: includeDir.appending(path: "llvm/Demangle/Demangle.h")
        )

        // NOTE: If you're updating to a newer llvm, you may have to manually
        // merge these with the newer version produced by the llvm build.
        print("\nCopying llvm config files")
        let configSource = importDataDir.appending(path: "include/llvm/Config")
        let configTarget = includeDir.appending(path: "llvm/Config")
        for name in ["config.h", "llvm-config.h", "abi-breaking.h", "caskit-prefix.h"] {
            try copy(
                from: configSource.appending(path: name),
                to: configTarget.appending(path: name)
            )
        }

        print("\nApplying patch")
        try applyPatch()

        print("\nSetup include directories for targets")
        for target in Imports.symlinkFarmTargets {
            try makeSymlinkFarm(forTarget: target)
        }
    }

    private func note(_ message: String) {
        var message = message.replacingOccurrences(of: llvmRoot.path, with: "<LLVM>")
        message = message.replacingOccurrences(of: packageRoot.path, with: "<PACKAGE>")
        print("note: \(message)")
    }

    private func copy(from source: URL, to destination: URL) throws {
        note("cp \(source.path) \(destination.path)")
        try fm.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }

    /// Copies `llvm/include/llvm/<dir>/<name>` if it exists.
    private func importHeader(dir: String, name: String) throws -> Bool {
        let source = llvmRoot.appending(path: "llvm/include/llvm/\(dir)/\(name)")
        guard fm.fileExists(atPath: source.path) else { return false }
        try copy(from: source, to: includeDir.appending(path: "llvm/\(dir)/\(name)"))
        return true
    }

    /// Copies `llvm/include/llvm-c/<name>` if it exists.
    private func importCHeader(name: String) throws -> Bool {
        let source = llvmRoot.appending(path: "llvm/include/llvm-c/\(name)")
        guard fm.fileExists(atPath: source.path) else { return false }
        try copy(from: source, to: includeDir.appending(path: "llvm-c/\(name)"))
        return true
    }

    /// Copies `llvm/lib/<dir>/<name>` into the vendored `lib/LLVM<dir>` if it exists.
    private func importSource(dir: String, name: String) throws -> Bool {
        let source = llvmRoot.appending(path: "llvm/lib/\(dir)/\(name)")
        guard fm.fileExists(atPath: source.path) else { return false }
        try copy(from: source, to: vendorDir.appending(path: "lib/LLVM\(dir)/\(name)"))
        return true
    }

    private func verify(_ name: String, component: String, found: Bool) throws {
        guard found else {
            throw PluginError("'\(name)' source not found in '\(component)'")
        }
    }

    /// A source is a leaf if it pulls in no other llvm header, in which case the
    /// prefix header has to be included directly rather than inherited.
    private func isLeaf(path: URL, contents: String) -> Bool {
        if path.lastPathComponent == "DebugOptions.h" { return false }
        return !contents.contains(#/#[ ]*include[ ]*"llvm/#)
    }

    /// Whether the prefix header is already in effect for this source.
    private func includesPrefix(_ contents: String) -> Bool {
        contents.contains("CASKIT_LLVM_PREFIX_H") || contents.contains("caskit-prefix.h")
    }

    private func addingPrefix(to contents: String) throws -> String {
        // Prefer just after the header guard, so the guard stays first.
        let guardPattern = #/#ifndef *(?<name>[A-Za-z0-9_]*)\n#define *\k<name> *\n/#
        if let match = contents.firstMatch(of: guardPattern) {
            let end = match.range.upperBound
            return contents[..<end] + "\n" + prefixInclude + contents[end...]
        }
        if let include = contents.range(of: "#include") {
            return contents[..<include.lowerBound] + prefixInclude + contents[include.lowerBound...]
        }
        // If we ever hit this, we could find the end of the copyright header comment.
        throw PluginError("could not find existing #include or header guards")
    }

    private func addPrefixHeaders(under base: URL) throws {
        guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey])
        else { return }

        for case let url as URL in walker {
            guard ["h", "cpp", "c"].contains(url.pathExtension) else { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                values.isRegularFile == true
            else { continue }

            let contents = try String(contentsOf: url, encoding: .utf8)
            // Skip sources that inherit the prefix via another llvm header, and
            // sources that already have it.
            guard isLeaf(path: url, contents: contents), !includesPrefix(contents) else { continue }

            note("adding prefix header to \(url.path)")
            try addingPrefix(to: contents).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// LLVM already renames the BLAKE3 C symbols to `llvm_blake3_*`; rename them
    /// once more so they cannot collide with the copy inside an LLVM that is
    /// loaded into the same process. Macros (`LLVM_BLAKE3_*`) are left alone.
    private func renameBLAKE3Symbols() throws {
        var files = [
            includeDir.appending(path: "llvm-c/blake3.h"),
            includeDir.appending(path: "llvm/Support/BLAKE3.h"),
        ]
        files += try fm.contentsOfDirectory(at: blake3Dir, includingPropertiesForKeys: nil)
            .filter { ["c", "h", "S"].contains($0.pathExtension) }

        for url in files {
            let contents = try String(contentsOf: url, encoding: .utf8)
            let renamed = contents.replacingOccurrences(of: "llvm_blake3_", with: "caskit_blake3_")
                // The prefix header keeps its file name.
                .replacingOccurrences(of: "caskit_blake3_prefix.h", with: "llvm_blake3_prefix.h")
            guard renamed != contents else { continue }
            note("renaming llvm_blake3_ symbols in \(url.path)")
            try renamed.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func applyPatch() throws {
        let patch = vendorDir.appending(path: "llvm-patch.diff")
        guard let handle = try? FileHandle(forReadingFrom: patch) else {
            throw PluginError("could not read \(patch.path)")
        }
        defer { try? handle.close() }

        let process = Process()
        process.executableURL = patchTool
        process.arguments = ["-p1"]
        process.currentDirectoryURL = vendorDir
        process.standardInput = handle

        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PluginError(
                "`patch -p1 < ThirdParty/LLVMCAS/llvm-patch.diff` failed with status "
                    + "\(process.terminationStatus). If the sandbox denied the write, re-run "
                    + "with --disable-sandbox."
            )
        }
    }

    private func makeSymlinkFarm(forTarget target: String) throws {
        let include = vendorDir.appending(path: "lib/\(target)/include")
        try fm.createDirectory(at: include, withIntermediateDirectories: true)

        for name in ["llvm", "llvm-c"] {
            let link = include.appending(path: name)
            guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil,
                !fm.fileExists(atPath: link.path)
            else { continue }
            note("ln -s ../../../include/\(name) \(link.path)")
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../../../include/\(name)")
        }

        // An empty modulemap keeps SwiftPM from synthesizing one over the
        // symlinked llvm headers.
        let modulemap = include.appending(path: "module.modulemap")
        if !fm.fileExists(atPath: modulemap.path) {
            note("touch \(modulemap.path)")
            try Data().write(to: modulemap)
        }
    }
}
