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
        propertyAttributes(kind, declaration, member)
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
        propertyAttributes(kind, declaration, member)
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

/// Turns a stored property into accessors over the record storage, and adds
/// a zero-copy `$name` view for `String` properties.
public struct CASPropertyMacro: AccessorMacro, PeerMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        let (index, isSubNode) = try arguments(node)
        guard let variable = declaration.as(VariableDeclSyntax.self), let name = propertyName(variable) else {
            throw MacroError("@_CASProperty applies to a stored property")
        }
        if isSubNode {
            return [
                """
                get {
                    if let _casFields = _casSubNode.detached {
                        return unsafeDowncast(_casFields, to: _CASFields.self).\(raw: name)
                    }
                    return _casRead(\(raw: index))
                }
                """,
                "set { _casMutableFields().\(raw: name) = newValue }",
            ]
        }
        return [
            "get { _casRead(\(raw: index)) }",
            "set { _casWrite(\(raw: index), newValue) }",
        ]
    }

    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let (index, isSubNode) = try arguments(node)
        guard let variable = declaration.as(VariableDeclSyntax.self), let name = propertyName(variable),
            let type = variable.bindings.first?.typeAnnotation?.type.trimmedDescription,
            ["String", "Swift.String"].contains(type)
        else {
            return []
        }
        let access = accessModifier(variable.modifiers)
        let bare = withoutBackticks(name)
        let detached =
            isSubNode
            ? """
                if let _casFields = _casSubNode.detached {
                    return CASKit.CASStringView(unsafeDowncast(_casFields, to: _CASFields.self).\(name))
                }

            """ : ""
        return [
            """
            /// The value of `\(raw: bare)` without creating a `String`.
            \(raw: access)var $\(raw: bare): CASKit.CASStringView {
            \(raw: detached)    return _casStringView(\(raw: index))
            }
            """
        ]
    }

    private static func arguments(_ node: AttributeSyntax) throws -> (index: String, isSubNode: Bool) {
        guard let arguments = node.arguments?.as(LabeledExprListSyntax.self),
            let literal = arguments.first?.expression.as(IntegerLiteralExprSyntax.self)
        else {
            throw MacroError("@_CASProperty requires a field index")
        }
        let isSubNode = arguments.contains {
            $0.label?.text == "subNode" && $0.expression.as(BooleanLiteralExprSyntax.self)?.literal.text == "true"
        }
        return (literal.literal.text, isSubNode)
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

    var protocolName: String {
        switch self {
        case .node: "CASKit.CASNodeProtocol"
        case .subNode: "CASKit.CASSubNodeProtocol"
        }
    }
}

struct StoredProperty {
    /// The name as written, with backticks if it has them.
    let name: String
    let type: TypeSyntax

    /// The name without backticks, for strings.
    var bareName: String { withoutBackticks(name) }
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

func withoutBackticks(_ name: String) -> String {
    name.hasPrefix("`") && name.hasSuffix("`") && name.count >= 2 ? String(name.dropFirst().dropLast()) : name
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

private func propertyName(_ variable: VariableDeclSyntax) -> String? {
    variable.bindings.first?.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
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
        properties.append(StoredProperty(name: pattern.identifier.text, type: type.trimmed))
    }
    return valid ? properties : nil
}

/// The access level to give generated members: the declaration's own.
private func accessModifier(_ modifiers: DeclModifierListSyntax) -> String {
    for modifier in modifiers {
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
    let access = accessModifier(declaration.modifiers)
    let name = typeName(node, structDecl)

    let fields = properties.map { "CASKit.CASRecordLayout.Field(\"\($0.bareName)\", (\($0.type)).self)" }
    let layoutFields =
        fields.isEmpty ? "[]" : "[\n" + fields.map { "        \($0)," }.joined(separator: "\n") + "\n    ]"
    let parameters = properties.map { "\($0.name): \($0.type)" }
    let arguments = properties.map { "\($0.name): \($0.name)" }.joined(separator: ", ")

    var members: [DeclSyntax] = [
        "\(raw: access)static var _casTypeName: String { \(literal: name) }",
        "\(raw: access)static let _casLayout = CASKit.CASRecordLayout(typeName: _casTypeName, fields: \(raw: layoutFields))",
    ]

    switch kind {
    case .node:
        let encodes = properties.map { "    _casWriter.encodeField(\($0.name))" }.joined(separator: "\n")
        let draftFields = properties.map { "    \(access)var \($0.name): \($0.type)" }.joined(separator: "\n")
        let fromDraft = properties.map { "\($0.name): draft.\($0.name), " }.joined()
        let storeParameter = "in _casStore: CASKit.CASStore = CASKit.CASStore.current"
        members += [
            "\(raw: access)var _casNode: CASKit.CASNodeStorage",
            """
            \(raw: access)init(_casNode: CASKit.CASNodeStorage) {
                self._casNode = _casNode
            }
            """,
            """
            \(raw: access)init(\(raw: (parameters + [storeParameter]).joined(separator: ", "))) {
                var _casWriter = CASKit.CASRecordWriter()
                _casWriter.beginRecord(Self._casLayout)
            \(raw: encodes)
                self._casNode = _casWriter.sealNode(Self.self, in: _casStore)
            }
            """,
            """
            /// The fields of a value as plain stored properties: edit a draft to
            /// change several fields, then store the result once with `update`.
            \(raw: access)struct Draft {
            \(raw: draftFields)
            }
            """,
            """
            /// The value's fields, decoded.
            \(raw: access)func draft() -> Draft {
                Draft(\(raw: arguments))
            }
            """,
            """
            /// Changes several fields, storing the new value once.
            \(raw: access)mutating func update(_ body: (inout Draft) throws -> Void) rethrows {
                var draft = draft()
                try body(&draft)
                self = Self(\(raw: fromDraft)in: casStore)
            }
            """,
        ]
    case .subNode:
        let storedFields = properties.map { "    \(access)var \($0.name): \($0.type)" }.joined(separator: "\n")
        let assignments = properties.map { "        self.\($0.name) = \($0.name)" }.joined(separator: "\n")
        let encodes = properties.map { "        writer.encodeField(\($0.name))" }.joined(separator: "\n")
        let decodes = properties.enumerated().map { "\($1.name): _casRead(\($0))" }.joined(separator: ", ")
        let refChecks =
            properties.isEmpty
            ? "false"
            : properties.map { "(\($0.type)).casMayContainRefs(visiting: &visiting)" }
                .joined(separator: "\n        || ")
        members += [
            "\(raw: access)var _casSubNode: CASKit.CASSubNodeStorage",
            """
            \(raw: access)init(_casSubNode: CASKit.CASSubNodeStorage) {
                self._casSubNode = _casSubNode
            }
            """,
            """
            /// The fields of a value that isn't encoded yet.
            \(raw: access)final class _CASFields: CASKit.CASDetachedFields, @unchecked Sendable {
            \(raw: storedFields)

                \(raw: access)init(\(raw: parameters.joined(separator: ", "))) {
            \(raw: assignments)
                    super.init()
                }

                \(raw: access)override func casEncodeFields(to writer: inout CASKit.CASRecordWriter) {
            \(raw: encodes)
                }

                \(raw: access)override func casCopy() -> CASKit.CASDetachedFields {
                    _CASFields(\(raw: arguments))
                }
            }
            """,
            """
            \(raw: access)init(\(raw: parameters.joined(separator: ", "))) {
                self._casSubNode = CASKit.CASSubNodeStorage(detached: _CASFields(\(raw: arguments)))
            }
            """,
            """
            /// The fields, unique to this value, for a setter to change.
            \(raw: access)mutating func _casMutableFields() -> _CASFields {
                if _casSubNode.detached == nil {
                    _casSubNode = CASKit.CASSubNodeStorage(detached: _CASFields(\(raw: decodes)))
                } else if !isKnownUniquelyReferenced(&_casSubNode.detached) {
                    _casSubNode = CASKit.CASSubNodeStorage(detached: _casSubNode.detached!.casCopy())
                }
                return unsafeDowncast(_casSubNode.detached!, to: _CASFields.self)
            }
            """,
            """
            \(raw: access)static func _casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
                guard visiting.insert(ObjectIdentifier(Self.self)).inserted else { return false }
                return \(raw: refChecks)
            }
            """,
            """
            \(raw: access)static let _casHasRefs: Bool = {
                var visiting = Set<ObjectIdentifier>()
                return _casMayContainRefs(visiting: &visiting)
            }()
            """,
        ]
    }
    return members
}

private func propertyAttributes(
    _ kind: RecordKind,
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
    switch kind {
    case .node: return ["@_CASProperty(\(raw: index))"]
    case .subNode: return ["@_CASProperty(\(raw: index), subNode: true)"]
    }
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
