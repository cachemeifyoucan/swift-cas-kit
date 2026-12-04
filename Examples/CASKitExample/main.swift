// A tour of CASKit on a tiny syntax tree.
//
//     swift run CASKitExample

import CASKit
import Foundation

// MARK: - The model

enum TokenKind: UInt8, CASField {
    case keyword
    case identifier
    case punctuation
    case literal
}

/// Tokens are small and not useful as cache keys on their own, so they are
/// SubNodes: encoded inline, with no object of their own.
@CASSubNode
struct Token {
    var kind: TokenKind
    var text: String
}

@CASSubNode
struct Parameter {
    var name: Token
    var type: Token
}

/// Each statement is a node: identical statements anywhere are one object.
@CASNode
struct Statement {
    var tokens: [Token]
}

@CASNode
struct Function {
    var name: Token
    var parameters: [Parameter]
    var body: [Statement]
}

@CASNode
struct SourceFile {
    var path: String
    var functions: [Function]
}

/// A result to cache: results are nodes too, so they have IDs.
@CASNode
struct TokenCount {
    var count: Int
}

// MARK: - Helpers

func identifier(_ text: String) -> Token { Token(kind: .identifier, text: text) }
func punctuation(_ text: String) -> Token { Token(kind: .punctuation, text: text) }
func literal(_ text: String) -> Token { Token(kind: .literal, text: text) }

func returnStatement(_ value: String) -> Statement {
    Statement(tokens: [Token(kind: .keyword, text: "return"), literal(value)])
}

func makeFile() -> SourceFile {
    SourceFile(
        path: "Example.swift",
        functions: [
            Function(
                name: identifier("answer"),
                parameters: [],
                body: [returnStatement("42")]
            ),
            Function(
                name: identifier("add"),
                parameters: [
                    Parameter(name: identifier("a"), type: identifier("Int")),
                    Parameter(name: identifier("b"), type: identifier("Int")),
                ],
                body: [
                    Statement(tokens: [
                        Token(kind: .keyword, text: "return"), identifier("a"), punctuation("+"), identifier("b"),
                    ])
                ]
            ),
            Function(
                name: identifier("alsoAnswer"),
                parameters: [],
                body: [returnStatement("42")]  // The same statement as in `answer`.
            ),
        ]
    )
}

func section(_ title: String) {
    print("\n== \(title)")
}

// MARK: - The tour

section("Values live in the CAS from the start")
let file = makeFile()
print("file ID:            \(file.casID)")
print("function count:     \(file.functions.count)")
print("first function:     \(file.functions[0].name.text)")
print("add's parameters:   \(file.functions[1].parameters.map(\.name.text).joined(separator: ", "))")

section("Equal values are the same object")
let rebuilt = makeFile()
print("rebuilt == file:    \(rebuilt == file)  (an O(1) comparison)")
print("same ID:            \(rebuilt.casID == file.casID)")
let answerBody = file.functions[0].body[0]
let alsoAnswerBody = file.functions[2].body[0]
print("shared statement:   \(answerBody.casRef == alsoAnswerBody.casRef)  (`return 42` is stored once)")

section("Editing creates new objects only along the changed path")
var edited = file
edited.functions[1].name.text = "sum"
print("edited file ID:     \(edited.casID)")
print("original unchanged: \(file.functions[1].name.text)")
for (before, after) in zip(file.functions, edited.functions) {
    let status = before.casID == after.casID ? "unchanged, same object" : "changed"
    print("  \(before.name.text) -> \(after.name.text): \(status)")
}

section("IDs are cache keys")
/// Counts the tokens of each function, caching results by function ID.
/// Returns how many counts were actually computed.
func countTokens(in functions: [Function], store: CASStore) throws -> Int {
    var computations = 0
    for function in functions {
        _ = try store.memoize("token-count-v1", input: function) { function in
            computations += 1
            let count = 2 + function.parameters.count * 2 + function.body.map(\.tokens.count).reduce(0, +)
            return TokenCount(count: count)
        }
    }
    return computations
}
let computations = try countTokens(in: edited.functions + file.functions, store: CASStore.current)
print("6 lookups, \(computations) computations  (one per distinct function)")

section("Export to disk, then open by ID")
let directory = FileManager.default.temporaryDirectory.appending(path: "CASKitExample-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
do {
    let disk = try CASStore.onDisk(path: directory.path)
    let exported = try file.exported(to: disk)
    print("exported ID:        \(exported.casID)  (unchanged: \(exported.casID == file.casID))")
}
let reopened = try CASStore.onDisk(path: directory.path)
let loaded = try SourceFile(casID: file.casID, in: reopened)
print("loaded:             \(loaded.path) with \(loaded.functions.map(\.name.text))")
print("loaded == file:     \(loaded == file)")

section("Opening checks the type")
do {
    _ = try Function(casID: file.casID, in: reopened)
} catch {
    print("error:              \(error)")
}

try? FileManager.default.removeItem(at: directory)
