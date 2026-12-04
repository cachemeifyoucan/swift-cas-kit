import CASKit

// MARK: - CASKit model

enum TokenKind: UInt8, CASField, Codable {
    case keyword
    case identifier
    case punctuation
    case integer
    case string
    case `operator`
}

@CASSubNode
struct Token {
    var kind: TokenKind
    var text: String
    var leadingTrivia: String
    var trailingTrivia: String
}

/// Expressions are recursive SubNodes: a statement's whole expression tree
/// is stored inline in the statement's object.
@CASSubNode
struct Expr {
    var kind: UInt8
    var token: Token?
    var children: [Expr]
}

/// Statements are nodes, like `CodeBlockItem` in the proposed swift-syntax
/// policy: each is an object, so identical statements are stored once.
@CASNode
struct Statement {
    var keyword: Token?
    var expression: Expr
}

@CASSubNode
struct Parameter {
    var name: Token
    var colon: Token
    var type: Token
}

@CASNode
struct Function {
    var keyword: Token
    var name: Token
    var parameters: [Parameter]
    var body: [Statement]
}

@CASNode
struct File {
    var path: String
    var functions: [Function]
}

// MARK: - Plain Swift model (the baseline)

struct PToken: Codable, Hashable {
    var kind: TokenKind
    var text: String
    var leadingTrivia: String
    var trailingTrivia: String
}

struct PExpr: Codable, Hashable {
    var kind: UInt8
    var token: PToken?
    var children: [PExpr]
}

struct PStatement: Codable, Hashable {
    var keyword: PToken?
    var expression: PExpr
}

struct PParameter: Codable, Hashable {
    var name: PToken
    var colon: PToken
    var type: PToken
}

struct PFunction: Codable, Hashable {
    var keyword: PToken
    var name: PToken
    var parameters: [PParameter]
    var body: [PStatement]
}

struct PFile: Codable, Hashable {
    var path: String
    var functions: [PFunction]
}

// MARK: - Generator

/// A small deterministic PRNG (SplitMix64), so every run builds the same tree.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct WorkloadShape: CustomStringConvertible {
    var functions: Int
    var statementsPerFunction: Int
    var expressionDepth: Int
    /// The fraction of statements drawn from a small pool shared by all
    /// functions, like `return nil` or `i += 1` in real code.
    var sharedStatementFraction: Double

    var description: String {
        "\(functions) functions × \(statementsPerFunction) statements, expression depth \(expressionDepth), "
            + "\(Int(sharedStatementFraction * 100))% shared statements"
    }
}

/// Generates the plain tree that both models are built from.
struct Generator {
    var random = SplitMix64(state: 42)
    let names = ["value", "index", "count", "result", "buffer", "offset", "node", "element", "lhs", "rhs", "total"]
    let types = ["Int", "String", "Bool", "Double", "[UInt8]", "Node?"]
    let operators = ["+", "-", "*", "==", "<", "&&", "??"]

    mutating func token(_ kind: TokenKind, _ text: String, trailing: String = " ") -> PToken {
        PToken(kind: kind, text: text, leadingTrivia: "", trailingTrivia: trailing)
    }

    mutating func expression(depth: Int) -> PExpr {
        if depth == 0 || Int.random(in: 0..<4, using: &random) == 0 {
            if Bool.random(using: &random) {
                return PExpr(kind: 0, token: token(.identifier, names.randomElement(using: &random)!), children: [])
            }
            return PExpr(
                kind: 1,
                token: token(.integer, String(Int.random(in: 0..<1000, using: &random))),
                children: []
            )
        }
        let op = token(.operator, operators.randomElement(using: &random)!)
        return PExpr(
            kind: 2,
            token: op,
            children: [expression(depth: depth - 1), expression(depth: depth - 1)]
        )
    }

    mutating func statement(depth: Int) -> PStatement {
        let keyword: PToken? = Bool.random(using: &random) ? token(.keyword, "return") : nil
        return PStatement(keyword: keyword, expression: expression(depth: depth))
    }

    mutating func file(_ shape: WorkloadShape) -> PFile {
        let shared = (0..<16).map { _ in statement(depth: 2) }
        var functions: [PFunction] = []
        functions.reserveCapacity(shape.functions)
        for index in 0..<shape.functions {
            let parameters = (0..<Int.random(in: 0...4, using: &random)).map { _ in
                PParameter(
                    name: token(.identifier, names.randomElement(using: &random)!, trailing: ""),
                    colon: token(.punctuation, ":"),
                    type: token(.identifier, types.randomElement(using: &random)!, trailing: "")
                )
            }
            let body = (0..<shape.statementsPerFunction).map { _ in
                Double.random(in: 0..<1, using: &random) < shape.sharedStatementFraction
                    ? shared.randomElement(using: &random)!
                    : statement(depth: shape.expressionDepth)
            }
            functions.append(
                PFunction(
                    keyword: token(.keyword, "func"),
                    name: token(.identifier, "function\(index)", trailing: ""),
                    parameters: parameters,
                    body: body
                )
            )
        }
        return PFile(path: "Generated.swift", functions: functions)
    }
}

// MARK: - Building the models

extension PToken {
    var cas: Token { Token(kind: kind, text: text, leadingTrivia: leadingTrivia, trailingTrivia: trailingTrivia) }
    var copy: PToken { PToken(kind: kind, text: text, leadingTrivia: leadingTrivia, trailingTrivia: trailingTrivia) }
}

extension PExpr {
    var cas: Expr { Expr(kind: kind, token: token?.cas, children: children.map(\.cas)) }
    var copy: PExpr { PExpr(kind: kind, token: token?.copy, children: children.map(\.copy)) }
}

extension PStatement {
    var cas: Statement { Statement(keyword: keyword?.cas, expression: expression.cas) }
    var copy: PStatement { PStatement(keyword: keyword?.copy, expression: expression.copy) }
}

extension PParameter {
    var cas: Parameter { Parameter(name: name.cas, colon: colon.cas, type: type.cas) }
    var copy: PParameter { PParameter(name: name.copy, colon: colon.copy, type: type.copy) }
}

extension PFunction {
    var cas: Function {
        Function(keyword: keyword.cas, name: name.cas, parameters: parameters.map(\.cas), body: body.map(\.cas))
    }
    var copy: PFunction {
        PFunction(keyword: keyword.copy, name: name.copy, parameters: parameters.map(\.copy), body: body.map(\.copy))
    }
}

extension PFile {
    /// The tree as a CASKit value, built in `CASStore.current`.
    var cas: File { File(path: path, functions: functions.map(\.cas)) }
    /// A fresh deep copy: every array rebuilt, as constructing it would.
    var copy: PFile { PFile(path: path, functions: functions.map(\.copy)) }
}

// MARK: - Traversal

/// Visits every token, the way a formatter or a linter would read a tree.
struct TokenStatistics: Equatable {
    var tokens = 0
    var bytes = 0

    mutating func visit(_ token: Token) {
        tokens += 1
        bytes += token.text.utf8.count + token.leadingTrivia.utf8.count + token.trailingTrivia.utf8.count
    }

    /// Like `visit(_: Token)`, but with the zero-copy `$` views: no `String`s.
    mutating func visitViews(_ token: Token) {
        tokens += 1
        bytes += token.$text.utf8Count + token.$leadingTrivia.utf8Count + token.$trailingTrivia.utf8Count
    }

    mutating func visitViews(_ expression: Expr) {
        if let token = expression.token { visitViews(token) }
        for child in expression.children { visitViews(child) }
    }

    init(views file: File) {
        for function in file.functions {
            visitViews(function.keyword)
            visitViews(function.name)
            for parameter in function.parameters {
                visitViews(parameter.name)
                visitViews(parameter.colon)
                visitViews(parameter.type)
            }
            for statement in function.body {
                if let keyword = statement.keyword { visitViews(keyword) }
                visitViews(statement.expression)
            }
        }
    }

    mutating func visit(_ token: PToken) {
        tokens += 1
        bytes += token.text.utf8.count + token.leadingTrivia.utf8.count + token.trailingTrivia.utf8.count
    }

    mutating func visit(_ expression: Expr) {
        if let token = expression.token { visit(token) }
        for child in expression.children { visit(child) }
    }

    mutating func visit(_ expression: PExpr) {
        if let token = expression.token { visit(token) }
        for child in expression.children { visit(child) }
    }

    init(_ file: File) {
        for function in file.functions {
            visit(function.keyword)
            visit(function.name)
            for parameter in function.parameters {
                visit(parameter.name)
                visit(parameter.colon)
                visit(parameter.type)
            }
            for statement in function.body {
                if let keyword = statement.keyword { visit(keyword) }
                visit(statement.expression)
            }
        }
    }

    init(_ file: PFile) {
        for function in file.functions {
            visit(function.keyword)
            visit(function.name)
            for parameter in function.parameters {
                visit(parameter.name)
                visit(parameter.colon)
                visit(parameter.type)
            }
            for statement in function.body {
                if let keyword = statement.keyword { visit(keyword) }
                visit(statement.expression)
            }
        }
    }
}

// MARK: - A hand-written binary codec (the fastest baseline)

/// A compact, deterministic encoding of the plain model: what an application
/// would write by hand to serialize quickly when it needs to.
struct BinaryWriter {
    var bytes: [UInt8] = []

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u32(_ value: Int) {
        withUnsafeBytes(of: UInt32(value).littleEndian) { bytes.append(contentsOf: $0) }
    }

    mutating func string(_ value: String) {
        var value = value
        value.withUTF8 { utf8 in
            u32(utf8.count)
            bytes.append(contentsOf: utf8)
        }
    }

    mutating func token(_ token: PToken) {
        u8(token.kind.rawValue)
        string(token.text)
        string(token.leadingTrivia)
        string(token.trailingTrivia)
    }

    mutating func optionalToken(_ token: PToken?) {
        if let token {
            u8(1)
            self.token(token)
        } else {
            u8(0)
        }
    }

    mutating func expression(_ expression: PExpr) {
        u8(expression.kind)
        optionalToken(expression.token)
        u32(expression.children.count)
        for child in expression.children { self.expression(child) }
    }

    mutating func file(_ file: PFile) {
        string(file.path)
        u32(file.functions.count)
        for function in file.functions {
            token(function.keyword)
            token(function.name)
            u32(function.parameters.count)
            for parameter in function.parameters {
                token(parameter.name)
                token(parameter.colon)
                token(parameter.type)
            }
            u32(function.body.count)
            for statement in function.body {
                optionalToken(statement.keyword)
                expression(statement.expression)
            }
        }
    }
}

struct BinaryReader {
    let bytes: [UInt8]
    var offset = 0

    mutating func u8() -> UInt8 {
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u32() -> Int {
        defer { offset += 4 }
        return bytes.withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
    }

    mutating func string() -> String {
        let count = u32()
        defer { offset += count }
        return String(decoding: bytes[offset..<(offset + count)], as: UTF8.self)
    }

    mutating func token() -> PToken {
        PToken(kind: TokenKind(rawValue: u8())!, text: string(), leadingTrivia: string(), trailingTrivia: string())
    }

    mutating func optionalToken() -> PToken? {
        u8() == 0 ? nil : token()
    }

    mutating func expression() -> PExpr {
        let kind = u8()
        let token = optionalToken()
        let children = (0..<u32()).map { _ in expression() }
        return PExpr(kind: kind, token: token, children: children)
    }

    mutating func file() -> PFile {
        let path = string()
        let functions = (0..<u32()).map { _ in
            PFunction(
                keyword: token(),
                name: token(),
                parameters: (0..<u32()).map { _ in PParameter(name: token(), colon: token(), type: token()) },
                body: (0..<u32()).map { _ in PStatement(keyword: optionalToken(), expression: expression()) }
            )
        }
        return PFile(path: path, functions: functions)
    }
}

extension PFile {
    var binaryEncoded: [UInt8] {
        var writer = BinaryWriter()
        writer.file(self)
        return writer.bytes
    }

    init(binary bytes: [UInt8]) {
        var reader = BinaryReader(bytes: bytes)
        self = reader.file()
    }
}
