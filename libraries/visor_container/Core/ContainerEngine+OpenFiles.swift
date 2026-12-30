// The guest's cached files given back while it runs (docs/containers.md,
// "The files it keeps open"): each keeps a file open on the Mac, and agents
// that list whole trees as they start filled the Mac's table.

import Foundation

extension ContainerEngine {
    /// The last drop of a boot's: when, what was open after it, and how
    /// long until the next.
    struct LastDrop {
        var generation: Int
        var at: Date
        var left: Int
        var wait: TimeInterval
    }

    struct DropTimedOut: Error, CustomStringConvertible {
        var limit: Duration
        var description: String { "no answer within \(limit)" }
    }

    /// After a drop that helped: several agents starting together can fill
    /// the table again within a minute.
    static let nextDropWait: TimeInterval = 15
    /// After one that freed little, as something else holds the files
    /// then: doubled each time, up to `longestDropWait`.
    static let dropWait: TimeInterval = 120
    static let longestDropWait: TimeInterval = 3600

    /// Looked at every few seconds, apart from the idle stop's look, which
    /// never waits for it. One at a time.
    public func giveBackOpenFiles() async {
        guard !dropping, let machine, let before = context.openFiles(), before.tooMany else { return }
        let now = context.now()
        let booted = generation
        let last = lastDrop.flatMap { $0.generation == booted ? $0 : nil }
        if let last {
            let since = now.timeIntervalSince(last.at)
            // Risen a good deal since: the guest has cached files again,
            // whatever else held the rest.
            let risen = before.open - last.left > before.enough / 4
            guard since >= (risen ? Self.nextDropWait : last.wait) else { return }
        }
        dropping = true
        defer { dropping = false }
        var failure: String?
        do {
            try await Self.within(context.checkTimeout) { try await machine.dropFileCache() }
            // The Mac closes them as the guest's word comes in.
            try? await Task.sleep(for: context.checkRetryPause)
        } catch {
            failure = Self.describe(error)
        }
        let after = context.openFiles() ?? before
        let freedLittle = failure != nil || before.open - after.open < before.open / 10
        let wait = freedLittle ? min(max((last?.wait ?? 0) * 2, Self.dropWait), Self.longestDropWait) : Self.nextDropWait
        lastDrop = LastDrop(generation: booted, at: now, left: after.open, wait: wait)
        let of = "of \(after.most) (\(after.mostPerProcess) for one process)"
        if let failure {
            context.log("container: warning: this Mac has \(before.open) files open, \(of), and the guest's cached ones couldn't be dropped: \(failure)")
        } else if !freedLittle {
            saidDropFreedLittle = false
            context.log("container: the guest's cached files dropped: this Mac had \(before.open) files open, and has \(after.open)")
        } else if !saidDropFreedLittle {
            saidDropFreedLittle = true
            context.log("container: warning: this Mac has \(after.open) files open, \(of), and dropping the guest's cached ones freed little "
                        + "(\(before.open) before): something else holds them. Tried again less and less often")
        }
        if after.nearlyOut { context.log("container: warning: this Mac is nearly out of files: \(after.open) open, \(of)") }
    }

    /// `work`, given up on after `limit`: a call that never ends, and
    /// doesn't heed being cancelled, is left behind.
    static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let (first, ended) = AsyncThrowingStream<T, any Error>.makeStream()
        let working = Task {
            do {
                ended.yield(try await work())
                ended.finish()
            } catch {
                ended.finish(throwing: error)
            }
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            ended.finish(throwing: DropTimedOut(limit: limit))
        }
        defer {
            working.cancel()
            timer.cancel()
        }
        for try await done in first { return done }
        throw CancellationError()
    }
}
