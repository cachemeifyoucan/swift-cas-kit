import CASCore

extension CASStore {
    /// Returns the result of `function` for `input`, computing it with
    /// `compute` only if this store hasn't cached it.
    ///
    /// The cache key is derived from `function` and the input's ID, so any
    /// change to the input, however deep, is a different key. Results are
    /// cached in the store's action cache, which persists with on-disk and
    /// plugin stores.
    ///
    /// `compute` must be deterministic: a key maps to one result forever. If
    /// two callers race and compute different results, the first one cached
    /// wins and both get it.
    ///
    /// - Parameter function: Names the computation; change it whenever the
    ///   computation changes, such as `"token-count-v2"`.
    public func memoize<Input: CASNodeProtocol, Output: CASNodeProtocol>(
        _ function: String,
        input: Input,
        as type: Output.Type = Output.self,
        _ compute: (Input) throws -> Output
    ) throws -> Output {
        let key = try memoKey(function, input: input)
        if let cached = try cachedValue(forKey: key) {
            return try Output(casID: cached, in: self)
        }
        let output = try compute(input).exported(to: self)
        do {
            try cacheValue(output.casID, forKey: key)
        } catch {
            // Another caller cached a result first; theirs is the one.
            if let cached = try cachedValue(forKey: key) {
                return try Output(casID: cached, in: self)
            }
            throw error
        }
        return output
    }

    /// Returns the result of `function` for `inputs`, computing it with
    /// `compute` only if this store hasn't cached it.
    ///
    /// Unlike ``memoize(_:input:as:_:)``, the inputs are IDs, of anything:
    /// for example the ID of a declaration and the interface IDs of what it
    /// depends on, which together key the result of type-checking it. The
    /// inputs don't need to be in this store, or even in its hash schema.
    ///
    /// `compute` must be deterministic: a key maps to one result forever.
    public func memoize<Output: CASNodeProtocol>(
        _ function: String,
        inputs: [CASID],
        as type: Output.Type = Output.self,
        _ compute: () throws -> Output
    ) throws -> Output {
        var data = Array("caskit.memo.inputs.v1\n\(function)\n".utf8)
        for input in inputs {
            data += Array("\(input.schema)\n".utf8)
            data.append(UInt8(input.byteCount))
            data += input.bytes
        }
        let key = id(of: try store(data: data))
        if let cached = try cachedValue(forKey: key) {
            return try Output(casID: cached, in: self)
        }
        let output = try compute().exported(to: self)
        do {
            try cacheValue(output.casID, forKey: key)
        } catch {
            if let cached = try cachedValue(forKey: key) {
                return try Output(casID: cached, in: self)
            }
            throw error
        }
        return output
    }

    /// The action cache key of `function` applied to `input`: the ID of an
    /// object naming the function and referencing the input.
    private func memoKey<Input: CASNodeProtocol>(_ function: String, input: Input) throws -> CASID {
        let inputRef = try CASRefEntry(store: input.casStore, ref: input.casRef).ref(in: self)
        let key = try store(data: Array("caskit.memo.v1\n\(function)".utf8), refs: [inputRef])
        return id(of: key)
    }
}
