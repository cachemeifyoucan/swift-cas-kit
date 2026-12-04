// MARK: - Integers

/// An integer type encoded as a fixed-width little-endian integer.
public protocol CASIntegerField: CASField, FixedWidthInteger {
    /// The type the value is encoded as. `Int` and `UInt` are always encoded
    /// as 64-bit values, so encodings don't depend on the platform.
    associatedtype CASEncoding: FixedWidthInteger
}

extension CASIntegerField {
    @inlinable
    public static var casLayout: CASFieldLayout { .fixed(bytes: MemoryLayout<CASEncoding>.size) }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        writer.writeFixed(CASEncoding(truncatingIfNeeded: self))
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> Self {
        Self(truncatingIfNeeded: decoder.load(CASEncoding.self))
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        try context.expect(decoder, bytes: MemoryLayout<CASEncoding>.size)
        guard Self(exactly: decoder.load(CASEncoding.self)) != nil else {
            throw context.malformed("value does not fit in \(Self.self)")
        }
    }
}

extension Int8: CASIntegerField {
    public typealias CASEncoding = Int8
    public static var casTypeDescriptor: String { "Int8" }
}
extension Int16: CASIntegerField {
    public typealias CASEncoding = Int16
    public static var casTypeDescriptor: String { "Int16" }
}
extension Int32: CASIntegerField {
    public typealias CASEncoding = Int32
    public static var casTypeDescriptor: String { "Int32" }
}
extension Int64: CASIntegerField {
    public typealias CASEncoding = Int64
    public static var casTypeDescriptor: String { "Int64" }
}
extension Int: CASIntegerField {
    public typealias CASEncoding = Int64
    public static var casTypeDescriptor: String { "Int64" }
}
extension UInt8: CASIntegerField {
    public typealias CASEncoding = UInt8
    public static var casTypeDescriptor: String { "UInt8" }
}
extension UInt16: CASIntegerField {
    public typealias CASEncoding = UInt16
    public static var casTypeDescriptor: String { "UInt16" }
}
extension UInt32: CASIntegerField {
    public typealias CASEncoding = UInt32
    public static var casTypeDescriptor: String { "UInt32" }
}
extension UInt64: CASIntegerField {
    public typealias CASEncoding = UInt64
    public static var casTypeDescriptor: String { "UInt64" }
}
extension UInt: CASIntegerField {
    public typealias CASEncoding = UInt64
    public static var casTypeDescriptor: String { "UInt64" }
}

// MARK: - Bool

extension Bool: CASField {
    @inlinable
    public static var casLayout: CASFieldLayout { .fixed(bytes: 1) }
    public static var casTypeDescriptor: String { "Bool" }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        writer.writeFixed(UInt8(self ? 1 : 0))
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> Bool {
        decoder.load(UInt8.self) != 0
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        try context.expect(decoder, bytes: 1)
        guard decoder.load(UInt8.self) <= 1 else {
            throw context.malformed("Bool must be 0 or 1")
        }
    }
}

// MARK: - Floating point

/// Floating-point values are stored canonically: `-0.0` as `0.0`, and every
/// NaN as the default quiet NaN, so equal values encode equally. (NaNs then
/// compare equal as CASKit values, unlike as Swift floating-point values.)
extension Double: CASField {
    @inlinable
    public static var casLayout: CASFieldLayout { .fixed(bytes: 8) }
    public static var casTypeDescriptor: String { "Double" }

    @usableFromInline
    var canonicalBitPattern: UInt64 {
        if isNaN { return Double.nan.bitPattern }
        if self == 0 { return 0 }
        return bitPattern
    }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        writer.writeFixed(canonicalBitPattern)
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> Double {
        Double(bitPattern: decoder.load(UInt64.self))
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        try context.expect(decoder, bytes: 8)
        let bits = decoder.load(UInt64.self)
        guard Double(bitPattern: bits).canonicalBitPattern == bits else {
            throw context.malformed("Double is not in canonical form")
        }
    }
}

extension Float: CASField {
    @inlinable
    public static var casLayout: CASFieldLayout { .fixed(bytes: 4) }
    public static var casTypeDescriptor: String { "Float" }

    @usableFromInline
    var canonicalBitPattern: UInt32 {
        if isNaN { return Float.nan.bitPattern }
        if self == 0 { return 0 }
        return bitPattern
    }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        writer.writeFixed(canonicalBitPattern)
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> Float {
        Float(bitPattern: decoder.load(UInt32.self))
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        try context.expect(decoder, bytes: 4)
        let bits = decoder.load(UInt32.self)
        guard Float(bitPattern: bits).canonicalBitPattern == bits else {
            throw context.malformed("Float is not in canonical form")
        }
    }
}

// MARK: - String

extension String: CASField {
    @inlinable
    public static var casLayout: CASFieldLayout { .variableBytes }
    public static var casTypeDescriptor: String { "String" }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        var copy = self
        copy.withUTF8 { writer.append(bytes: UnsafeRawBufferPointer($0)) }
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> String {
        String(decoding: decoder.bytes, as: UTF8.self)
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        guard decoder.refCount == 0 else {
            throw context.malformed("String has refs")
        }
        guard String(validating: decoder.bytes, as: UTF8.self) != nil else {
            throw context.malformed("String is not valid UTF-8")
        }
    }
}

// MARK: - Optional

/// Encoded as a tag byte (0 for `nil`, 1 otherwise) followed by the wrapped
/// value.
extension Optional: CASField where Wrapped: CASField {
    @inlinable
    public static var casLayout: CASFieldLayout {
        CASFieldLayout(bytes: .variable, refs: Wrapped.casLayout.refs == .fixed(0) ? .fixed(0) : .variable)
    }

    public static var casTypeDescriptor: String { "Optional<\(Wrapped.casTypeDescriptor)>" }

    public static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
        Wrapped.casMayContainRefs(visiting: &visiting)
    }

    public static func casDescribe(into builder: inout CASSchemaBuilder) {
        Wrapped.casDescribe(into: &builder)
    }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        switch self {
        case .none:
            writer.append(UInt8(0))
        case .some(let wrapped):
            writer.append(UInt8(1))
            writer.encodeValue(wrapped)
        }
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> Wrapped? {
        guard decoder.load(UInt8.self) != 0 else { return nil }
        return Wrapped.casDecode(decoder.slice(bytes: 1..<decoder.bytes.count, refs: 0..<decoder.refCount))
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        guard decoder.bytes.count >= 1 else {
            throw context.malformed("Optional has no tag")
        }
        switch decoder.load(UInt8.self) {
        case 0:
            try context.expect(decoder, bytes: 1)
        case 1:
            let wrapped = decoder.slice(bytes: 1..<decoder.bytes.count, refs: 0..<decoder.refCount)
            try expectLayout(Wrapped.self, of: wrapped, context)
            try Wrapped.casValidate(wrapped, &context)
        default:
            throw context.malformed("Optional tag must be 0 or 1")
        }
    }
}

/// Throws unless `decoder`'s size matches `type`'s fixed sizes.
func expectLayout<F: CASField>(
    _ type: F.Type,
    of decoder: CASFieldDecoder,
    _ context: CASValidationContext
) throws(CASKitError) {
    if case .fixed(let size) = F.casLayout.bytes, decoder.bytes.count != size {
        throw context.malformed("expected \(size) bytes, found \(decoder.bytes.count)")
    }
    if case .fixed(let count) = F.casLayout.refs, decoder.refCount != count {
        throw context.malformed("expected \(count) refs, found \(decoder.refCount)")
    }
}

// MARK: - Array

/// Arrays use one of three encodings, chosen by the element type:
///
/// - Elements of only refs (nodes): the refs, and no bytes.
/// - Fixed-size elements: the elements packed back to back.
/// - Otherwise: `[u32 count][u32 byte ends][u32 ref ends][elements]`, where
///   the byte (ref) ends are only present if element bytes (refs) vary.
extension Array: CASField where Element: CASField {
    @usableFromInline
    enum Encoding {
        case refsOnly(refsPerElement: Int)
        case packed(bytes: Int, refs: Int)
        case table
    }

    @inlinable
    static var encoding: Encoding {
        switch (Element.casLayout.bytes, Element.casLayout.refs) {
        case (.fixed(0), .fixed(let refs)) where refs > 0:
            return .refsOnly(refsPerElement: refs)
        case (.fixed(let bytes), .fixed(let refs)) where bytes > 0:
            return .packed(bytes: bytes, refs: refs)
        default:
            return .table
        }
    }

    @inlinable
    public static var casLayout: CASFieldLayout {
        // Arrays of nodes have bytes too: the header of a chunked array.
        CASFieldLayout(bytes: .variable, refs: Element.casLayout.refs == .fixed(0) ? .fixed(0) : .variable)
    }

    public static var casTypeDescriptor: String { "Array<\(Element.casTypeDescriptor)>" }

    public static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
        Element.casMayContainRefs(visiting: &visiting)
    }

    public static func casDescribe(into builder: inout CASSchemaBuilder) {
        Element.casDescribe(into: &builder)
    }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        if Element.self == UInt8.self {
            unsafeBitCast(self, to: [UInt8].self).withUnsafeBytes { writer.append(bytes: $0) }
            return
        }
        switch Self.encoding {
        case .refsOnly(let refs):
            if refs == 1 && count > CASListChunking.directLimit {
                writer.appendChunkedList(self)
            } else {
                for element in self {
                    element.casEncode(to: &writer)
                }
            }
        case .packed(let size, _):
            for element in self {
                writer.fixedSlot = writer.appendZeros(size)
                element.casEncode(to: &writer)
            }
        case .table:
            let start = writer.byteCount
            let refBase = writer.refCount
            let variableBytes = Element.casLayout.bytes == .variable
            let variableRefs = Element.casLayout.refs == .variable
            writer.append(UInt32(count))
            let byteEnds = writer.appendZeros(variableBytes ? 4 * count : 0)
            let refEnds = writer.appendZeros(variableRefs ? 4 * count : 0)
            for (index, element) in enumerated() {
                writer.encodeValue(element)
                if variableBytes {
                    writer.writeU32(writer.byteCount - start, at: byteEnds + 4 * index)
                }
                if variableRefs {
                    writer.writeU32(writer.refCount - refBase, at: refEnds + 4 * index)
                }
            }
        }
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> [Element] {
        if Element.self == UInt8.self {
            return unsafeBitCast([UInt8](decoder.bytes), to: [Element].self)
        }
        let elements = Elements(decoder)
        return elements.indices.map { Element.casDecode(elements[$0]) }
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        let elements = try Elements(validating: decoder, context)
        for index in 0..<elements.count {
            try context.withPath("[\(index)]") { (context) throws(CASKitError) in
                let element = elements[index]
                try expectLayout(Element.self, of: element, context)
                try Element.casValidate(element, &context)
            }
        }
    }

    /// The decoders of an encoded array's elements.
    @usableFromInline
    struct Elements {
        @usableFromInline let decoder: CASFieldDecoder
        @usableFromInline let count: Int
        @usableFromInline let headerSize: Int
        /// For a chunked array of nodes: its leaf chunks, and the element
        /// count after each.
        @usableFromInline let leaves: [CASListChunking.Leaf]
        @usableFromInline let leafEnds: [Int]

        @inlinable
        var indices: Range<Int> { 0..<count }

        @inlinable
        init(_ decoder: CASFieldDecoder) {
            self.decoder = decoder
            var leaves: [CASListChunking.Leaf] = []
            var leafEnds: [Int] = []
            switch Array.encoding {
            case .refsOnly(let refs):
                if decoder.bytes.isEmpty {
                    count = decoder.refCount / refs
                } else {
                    count = decoder.u32(at: 0)
                    leaves = CASListChunking.leaves(of: decoder)
                    var end = 0
                    for leaf in leaves {
                        end += leaf.count
                        leafEnds.append(end)
                    }
                }
                headerSize = 0
            case .packed(let bytes, _):
                count = decoder.bytes.count / bytes
                headerSize = 0
            case .table:
                count = decoder.u32(at: 0)
                headerSize = 4 + 4 * count * Self.tableCount
            }
            self.leaves = leaves
            self.leafEnds = leafEnds
        }

        init(validating decoder: CASFieldDecoder, _ context: CASValidationContext) throws(CASKitError) {
            switch Array.encoding {
            case .refsOnly(let refs):
                if decoder.bytes.isEmpty {
                    guard decoder.refCount % refs == 0 else {
                        throw context.malformed("array of refs has \(decoder.refCount) refs")
                    }
                    guard refs != 1 || decoder.refCount <= CASListChunking.directLimit else {
                        throw context.malformed("array of \(decoder.refCount) nodes isn't chunked")
                    }
                } else {
                    guard refs == 1 else {
                        throw context.malformed("array of refs has \(decoder.bytes.count) bytes")
                    }
                    _ = try CASListChunking.validate(decoder, context)
                }
            case .packed(let bytes, let refs):
                let count = decoder.bytes.count / bytes
                guard decoder.bytes.count % bytes == 0, decoder.refCount == count * refs else {
                    throw context.malformed(
                        "packed array has \(decoder.bytes.count) bytes and \(decoder.refCount) refs"
                    )
                }
            case .table:
                guard decoder.bytes.count >= 4 else {
                    throw context.malformed("array has no count")
                }
                let count = decoder.u32(at: 0)
                let headerSize = 4 + 4 * count * Self.tableCount
                guard headerSize <= decoder.bytes.count else {
                    throw context.malformed("array count \(count) is out of bounds")
                }
                // Ends must be in order and cover the payload exactly.
                var byteEnd = headerSize
                var refEnd = 0
                for index in 0..<count {
                    switch Element.casLayout.bytes {
                    case .fixed(let size):
                        byteEnd += size
                    case .variable:
                        let end = decoder.u32(at: 4 + 4 * index)
                        guard end >= byteEnd else {
                            throw context.malformed("element \(index) ends at byte \(end), out of order")
                        }
                        byteEnd = end
                    }
                    switch Element.casLayout.refs {
                    case .fixed(let refs):
                        refEnd += refs
                    case .variable:
                        let offset = 4 + 4 * count * (Element.casLayout.bytes == .variable ? 1 : 0) + 4 * index
                        let end = decoder.u32(at: offset)
                        guard end >= refEnd else {
                            throw context.malformed("element \(index) ends at ref \(end), out of order")
                        }
                        refEnd = end
                    }
                }
                guard byteEnd == decoder.bytes.count, refEnd == decoder.refCount else {
                    throw context.malformed(
                        "array elements cover \(byteEnd) bytes and \(refEnd) refs of \(decoder.bytes.count) and \(decoder.refCount)"
                    )
                }
            }
            self.init(decoder)
        }

        @inlinable
        static var tableCount: Int {
            (Element.casLayout.bytes == .variable ? 1 : 0) + (Element.casLayout.refs == .variable ? 1 : 0)
        }

        @inlinable
        subscript(index: Int) -> CASFieldDecoder {
            switch Array.encoding {
            case .refsOnly(let refs):
                if leaves.isEmpty {
                    return decoder.slice(bytes: 0..<0, refs: (index * refs)..<((index + 1) * refs))
                }
                // Find the leaf chunk holding the element.
                var low = 0
                var high = leaves.count - 1
                while low < high {
                    let middle = (low + high) / 2
                    if leafEnds[middle] > index {
                        high = middle
                    } else {
                        low = middle + 1
                    }
                }
                let start = low == 0 ? 0 : leafEnds[low - 1]
                return CASFieldDecoder(
                    owner: leaves[low].owner,
                    bytes: UnsafeRawBufferPointer(start: nil, count: 0),
                    refBase: index - start,
                    refCount: 1
                )
            case .packed(let bytes, let refs):
                return decoder.slice(
                    bytes: (index * bytes)..<((index + 1) * bytes),
                    refs: (index * refs)..<((index + 1) * refs)
                )
            case .table:
                let byteRange: Range<Int>
                switch Element.casLayout.bytes {
                case .fixed(let size):
                    byteRange = (headerSize + index * size)..<(headerSize + (index + 1) * size)
                case .variable:
                    let start = index == 0 ? headerSize : decoder.u32(at: 4 + 4 * (index - 1))
                    byteRange = start..<decoder.u32(at: 4 + 4 * index)
                }
                let refRange: Range<Int>
                switch Element.casLayout.refs {
                case .fixed(let refs):
                    refRange = (index * refs)..<((index + 1) * refs)
                case .variable:
                    let table = 4 + 4 * count * (Element.casLayout.bytes == .variable ? 1 : 0)
                    let start = index == 0 ? 0 : decoder.u32(at: table + 4 * (index - 1))
                    refRange = start..<decoder.u32(at: table + 4 * index)
                }
                return decoder.slice(bytes: byteRange, refs: refRange)
            }
        }
    }
}

// MARK: - RawRepresentable

extension CASField where Self: RawRepresentable, RawValue: CASField {
    @inlinable
    public static var casLayout: CASFieldLayout { RawValue.casLayout }
    public static var casTypeDescriptor: String { "\(Self.self)(\(RawValue.casTypeDescriptor))" }

    public static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
        RawValue.casMayContainRefs(visiting: &visiting)
    }

    @inlinable
    public func casEncode(to writer: inout CASRecordWriter) {
        rawValue.casEncode(to: &writer)
    }

    @inlinable
    public static func casDecode(_ decoder: CASFieldDecoder) -> Self {
        guard let value = Self(rawValue: RawValue.casDecode(decoder)) else {
            fatalError("CASKit: invalid raw value for \(Self.self)")
        }
        return value
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        try RawValue.casValidate(decoder, &context)
        guard Self(rawValue: RawValue.casDecode(decoder)) != nil else {
            throw context.malformed("invalid raw value for \(Self.self)")
        }
    }
}

// MARK: - Dictionary and Set

/// Encoded with its keys sorted, so equal dictionaries encode equally
/// whatever their insertion order or the process's hash seed:
/// `[u32 keys byte end][u32 keys ref end][keys as an array][values as an array]`.
extension Dictionary: CASField where Key: CASField & Comparable, Value: CASField {
    public static var casLayout: CASFieldLayout {
        let noRefs = Key.casLayout.refs == .fixed(0) && Value.casLayout.refs == .fixed(0)
        return CASFieldLayout(bytes: .variable, refs: noRefs ? .fixed(0) : .variable)
    }

    public static var casTypeDescriptor: String {
        "Dictionary<\(Key.casTypeDescriptor), \(Value.casTypeDescriptor)>"
    }

    public static func casDescribe(into builder: inout CASSchemaBuilder) {
        Key.casDescribe(into: &builder)
        Value.casDescribe(into: &builder)
    }

    public static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
        Key.casMayContainRefs(visiting: &visiting) || Value.casMayContainRefs(visiting: &visiting)
    }

    public func casEncode(to writer: inout CASRecordWriter) {
        let sorted = self.sorted { $0.key < $1.key }
        let start = writer.byteCount
        let refBase = writer.refCount
        let header = writer.appendZeros(8)
        writer.encodeValue(sorted.map(\.key))
        writer.writeU32(writer.byteCount - start, at: header)
        writer.writeU32(writer.refCount - refBase, at: header + 4)
        writer.encodeValue(sorted.map(\.value))
    }

    static func parts(_ decoder: CASFieldDecoder) -> (keys: CASFieldDecoder, values: CASFieldDecoder) {
        let keysEnd = decoder.u32(at: 0)
        let keysRefEnd = decoder.u32(at: 4)
        return (
            decoder.slice(bytes: 8..<keysEnd, refs: 0..<keysRefEnd),
            decoder.slice(bytes: keysEnd..<decoder.bytes.count, refs: keysRefEnd..<decoder.refCount)
        )
    }

    public static func casDecode(_ decoder: CASFieldDecoder) -> [Key: Value] {
        let (keys, values) = parts(decoder)
        return Dictionary(uniqueKeysWithValues: zip([Key].casDecode(keys), [Value].casDecode(values)))
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        guard decoder.bytes.count >= 8 else {
            throw context.malformed("dictionary has no header")
        }
        let keysEnd = decoder.u32(at: 0)
        let keysRefEnd = decoder.u32(at: 4)
        guard keysEnd >= 8, keysEnd <= decoder.bytes.count, keysRefEnd <= decoder.refCount else {
            throw context.malformed("dictionary keys are out of bounds")
        }
        let (keys, values) = parts(decoder)
        try context.withPath("keys") { (context) throws(CASKitError) in
            try expectLayout([Key].self, of: keys, context)
            try [Key].casValidate(keys, &context)
        }
        try context.withPath("values") { (context) throws(CASKitError) in
            try expectLayout([Value].self, of: values, context)
            try [Value].casValidate(values, &context)
        }
        let decodedKeys = [Key].casDecode(keys)
        guard decodedKeys.count == [Value].casDecode(values).count else {
            throw context.malformed("dictionary has \(decodedKeys.count) keys but a different number of values")
        }
        guard zip(decodedKeys, decodedKeys.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw context.malformed("dictionary keys are not sorted and unique")
        }
    }
}

/// Encoded as an array of its elements, sorted.
extension Set: CASField where Element: CASField & Comparable {
    public static var casLayout: CASFieldLayout { [Element].casLayout }
    public static var casTypeDescriptor: String { "Set<\(Element.casTypeDescriptor)>" }

    public static func casDescribe(into builder: inout CASSchemaBuilder) {
        Element.casDescribe(into: &builder)
    }

    public static func casMayContainRefs(visiting: inout Set<ObjectIdentifier>) -> Bool {
        Element.casMayContainRefs(visiting: &visiting)
    }

    public func casEncode(to writer: inout CASRecordWriter) {
        sorted().casEncode(to: &writer)
    }

    public static func casDecode(_ decoder: CASFieldDecoder) -> Set<Element> {
        Set([Element].casDecode(decoder))
    }

    public static func casValidate(
        _ decoder: CASFieldDecoder,
        _ context: inout CASValidationContext
    ) throws(CASKitError) {
        try [Element].casValidate(decoder, &context)
        let elements = [Element].casDecode(decoder)
        guard zip(elements, elements.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw context.malformed("set elements are not sorted and unique")
        }
    }
}
