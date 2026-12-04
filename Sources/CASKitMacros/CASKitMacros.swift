import SwiftCompilerPlugin
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

@main
struct CASKitMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [
        CASNodeMacro.self,
        CASSubNodeMacro.self,
        CASPropertyMacro.self,
    ]
}

// MARK: - @CASNode and @CASSubNode

/// `@CASNode`: each value is a CAS object of its own.
public struct CASNodeMacro: MemberMacro, MemberAttributeMacro, ExtensionMacro {
    static let kind = RecordKind.node

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try members(kind, node, declaration, context)
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        propertyAttributes(declaration, member)
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        conformance(kind, declaration, type, protocols)
    }
}

/// `@CASSubNode`: values are encoded inline in the enclosing node.
public struct CASSubNodeMacro: MemberMacro, MemberAttributeMacro, ExtensionMacro {
    static let kind = RecordKind.subNode

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try members(kind, node, declaration, context)
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        propertyAttributes(declaration, member)
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        conformance(kind, declaration, type, protocols)
    }
}

// MARK: - @_CASProperty

/// Turns a stored property into accessors over the record storage.
public struct CASPropertyMacro: AccessorMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        guard
            let argument = node.arguments?.as(LabeledExprListSyntax.self)?.first,
            let literal = argument.expression.as(IntegerLiteralExprSyntax.self)
        else {
            throw MacroError("@_CASProperty requires a field index")
        }
        let index = literal.literal.text
        return [
            "get { _casRead(\(raw: index)) }",
            "set { _casWrite(\(raw: index), newValue) }",
        ]
    }
}

// MARK: - Implementation

enum RecordKind {
    case node
    case subNode

    var macroName: String {
        switch self {
        case .node: "@CASNode"
        case .subNode: "@CASSubNode"
        }
    }

    var storageName: String {
        switch self {
        case .node: "_casNode"
        case .subNode: "_casSubNode"
        }
    }

    var storageType: String {
        switch self {
        case .node: "CASKit.CASNodeStorage"
        case .subNode: "CASKit.CASSubNodeStorage"
        }
    }

    var protocolName: String {
        switch self {
        case .node: "CASKit.CASNodeProtocol"
        case .subNode: "CASKit.CASSubNodeProtocol"
        }
    }
}

struct StoredProperty {
    let name: String
    let type: TypeSyntax
    let declaration: VariableDeclSyntax
}

struct MacroError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct CASKitDiagnostic: DiagnosticMessage {
    let message: String
    var diagnosticID: MessageID { MessageID(domain: "CASKit", id: "error") }
    var severity: DiagnosticSeverity { .error }
}

private func isStatic(_ variable: VariableDeclSyntax) -> Bool {
    variable.modifiers.contains { ["static", "class"].contains($0.name.text) }
}

/// Whether `variable` declares storage: no accessors, or only observers.
private func isStored(_ variable: VariableDeclSyntax) -> Bool {
    guard let binding = variable.bindings.first, let accessors = binding.accessorBlock else {
        return true
    }
    switch accessors.accessors {
    case .getter:
        return false
    case .accessors(let list):
        return list.allSatisfy { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
    }
}

/// The candidate stored properties of a record type, in declaration order.
private func storedVariables(_ declaration: some DeclGroupSyntax) -> [VariableDeclSyntax] {
    declaration.memberBlock.members.compactMap { member in
        guard let variable = member.decl.as(VariableDeclSyntax.self), !isStatic(variable), isStored(variable) else {
            return nil
        }
        return variable
    }
}

/// Validates the stored properties, diagnosing what CASKit can't support.
private func storedProperties(
    _ kind: RecordKind,
    _ declaration: some DeclGroupSyntax,
    _ context: some MacroExpansionContext
) -> [StoredProperty]? {
    var properties: [StoredProperty] = []
    var valid = true
    func diagnose(_ node: some SyntaxProtocol, _ message: String) {
        context.diagnose(Diagnostic(node: Syntax(node), message: CASKitDiagnostic(message: message)))
        valid = false
    }
    for variable in storedVariables(declaration) {
        guard variable.bindingSpecifier.text == "var" else {
            diagnose(variable.bindingSpecifier, "\(kind.macroName) properties must be 'var'; they become accessors")
            continue
        }
        guard variable.bindings.count == 1, let binding = variable.bindings.first else {
            diagnose(variable, "\(kind.macroName) requires one property per declaration")
            continue
        }
        guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
            diagnose(binding.pattern, "\(kind.macroName) properties must be simple names")
            continue
        }
        guard let type = binding.typeAnnotation?.type else {
            diagnose(binding, "\(kind.macroName) properties need an explicit type")
            continue
        }
        if let initializer = binding.initializer {
            diagnose(initializer, "\(kind.macroName) properties cannot have an initial value")
            continue
        }
        if binding.accessorBlock != nil {
            diagnose(binding, "\(kind.macroName) properties cannot have observers")
            continue
        }
        if variable.modifiers.contains(where: { $0.name.text == "lazy" }) {
            diagnose(variable, "\(kind.macroName) properties cannot be 'lazy'")
            continue
        }
        properties.append(
            StoredProperty(name: pattern.identifier.text, type: type.trimmed, declaration: variable)
        )
    }
    return valid ? properties : nil
}

/// The access level to give generated members: the type's own.
private func accessModifier(_ declaration: some DeclGroupSyntax) -> String {
    for modifier in declaration.modifiers {
        switch modifier.name.text {
        case "public", "package": return modifier.name.text + " "
        case "open": return "public "
        default: continue
        }
    }
    return ""
}

/// The `name:` argument of the attribute, or the type's name.
private func typeName(_ node: AttributeSyntax, _ declaration: StructDeclSyntax) -> String {
    if let arguments = node.arguments?.as(LabeledExprListSyntax.self),
        let name = arguments.first(where: { $0.label?.text == "name" }),
        let literal = name.expression.as(StringLiteralExprSyntax.self),
        let value = literal.representedLiteralValue
    {
        return value
    }
    return declaration.name.text
}

private func members(
    _ kind: RecordKind,
    _ node: AttributeSyntax,
    _ declaration: some DeclGroupSyntax,
    _ context: some MacroExpansionContext
) throws -> [DeclSyntax] {
    guard let structDecl = declaration.as(StructDeclSyntax.self) else {
        throw MacroError("\(kind.macroName) can only be applied to a struct")
    }
    if structDecl.genericParameterClause != nil {
        throw MacroError("\(kind.macroName) does not support generic types yet")
    }
    guard let properties = storedProperties(kind, declaration, context) else {
        return []
    }
    let access = accessModifier(declaration)
    let name = typeName(node, structDecl)

    let fields = properties.map { "CASKit.CASRecordLayout.Field(\"\($0.name)\", (\($0.type)).self)" }
    let layoutFields =
        fields.isEmpty ? "[]" : "[\n" + fields.map { "        \($0)," }.joined(separator: "\n") + "\n    ]"

    var parameters = properties.map { "\($0.name): \($0.type)" }
    if kind == .node {
        parameters.append("in _casStore: CASKit.CASStore = CASKit.CASStore.current")
    }
    let encodes = properties.map { "    _casWriter.encodeField(\($0.name))" }.joined(separator: "\n")
    let finish =
        switch kind {
        case .node: "self._casNode = _casWriter.sealNode(Self.self, in: _casStore)"
        case .subNode: "self._casSubNode = CASKit.CASSubNodeStorage(decoder: _casWriter.finishSubNode())"
        }

    return [
        "\(raw: access)var \(raw: kind.storageName): \(raw: kind.storageType)",
        """
        \(raw: access)init(\(raw: kind.storageName): \(raw: kind.storageType)) {
            self.\(raw: kind.storageName) = \(raw: kind.storageName)
        }
        """,
        "\(raw: access)static var _casTypeName: String { \(literal: name) }",
        "\(raw: access)static let _casLayout = CASKit.CASRecordLayout(typeName: _casTypeName, fields: \(raw: layoutFields))",
        """
        \(raw: access)init(\(raw: parameters.joined(separator: ", "))) {
            var _casWriter = CASKit.CASRecordWriter()
            _casWriter.beginRecord(Self._casLayout)
        \(raw: encodes)
            \(raw: finish)
        }
        """,
    ]
}

private func propertyName(_ variable: VariableDeclSyntax) -> String? {
    variable.bindings.first?.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
}

private func propertyAttributes(
    _ declaration: some DeclGroupSyntax,
    _ member: some DeclSyntaxProtocol
) -> [AttributeSyntax] {
    guard let variable = member.as(VariableDeclSyntax.self), let name = propertyName(variable) else { return [] }
    // `member` isn't necessarily a node of `declaration`'s tree, so match by
    // name, which is unique among the type's properties.
    let stored = storedVariables(declaration)
    guard let index = stored.firstIndex(where: { propertyName($0) == name }), !isStatic(variable),
        isStored(variable)
    else {
        return []
    }
    // Leave invalid properties alone; the member macro diagnoses them.
    guard variable.bindingSpecifier.text == "var", variable.bindings.count == 1,
        let binding = variable.bindings.first, binding.typeAnnotation != nil, binding.initializer == nil,
        binding.accessorBlock == nil
    else {
        return []
    }
    return ["@_CASProperty(\(raw: index))"]
}

private func conformance(
    _ kind: RecordKind,
    _ declaration: some DeclGroupSyntax,
    _ type: some TypeSyntaxProtocol,
    _ protocols: [TypeSyntax]
) -> [ExtensionDeclSyntax] {
    guard declaration.is(StructDeclSyntax.self), !protocols.isEmpty else { return [] }
    let decl: DeclSyntax = "extension \(type.trimmed): \(raw: kind.protocolName) {}"
    return [decl.cast(ExtensionDeclSyntax.self)]
}
