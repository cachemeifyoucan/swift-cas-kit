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

    /// The action cache key of `function` applied to `input`: the ID of an
    /// object naming the function and referencing the input.
    private func memoKey<Input: CASNodeProtocol>(_ function: String, input: Input) throws -> CASID {
        let inputRef = try CASRefEntry(store: input.casStore, ref: input.casRef).ref(in: self)
        let key = try store(data: Array("caskit.memo.v1\n\(function)".utf8), refs: [inputRef])
        return id(of: key)
    }
}
