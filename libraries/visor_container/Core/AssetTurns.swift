// Two containers, one folder of assets: each prepares it in turn. Both
// started at once with a new image, they unpacked it side by side, and the
// second couldn't move its copy into the first's place.

actor AssetTurns {
    static let shared = AssetTurns()

    /// The last to have asked, by folder: done, whether it worked or not.
    private var last: [String: Task<Void, Never>] = [:]

    /// `work`, once what asked before it for `folder` is done.
    func run<Value: Sendable>(_ folder: String, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let before = last[folder]
        let task = Task {
            await before?.value
            return try await work()
        }
        last[folder] = Task { _ = await task.result }
        return try await task.value
    }
}
