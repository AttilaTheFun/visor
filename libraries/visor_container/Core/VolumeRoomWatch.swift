// Visor's volume looked at now and then, and its owner told when it runs
// low: once each time it does, over Visor's restarts too, with what takes
// the most of it. Nothing is deleted here.

import Foundation

public actor VolumeRoomWatch {
    private let volume: URL
    /// What was said, while it's low; none otherwise.
    private let file: URL
    private let space: @Sendable (URL) -> (free: Int, total: Int)?
    private let measure: @Sendable () -> [VolumeRoom.Part]
    private let tell: @Sendable (String) -> Void
    private let log: @Sendable (String) -> Void
    private let now: @Sendable () -> Date
    private var low: VolumeRoom?
    private var loop: Task<Void, Never>?
    private var looking = false
    /// Its folders have many files: while it stays low, measured once a day.
    static let measuredFor: TimeInterval = 24 * 3600

    public init(volume: URL, file: URL, space: @escaping @Sendable (URL) -> (free: Int, total: Int)? = { VolumeRoom.space(at: $0) },
                measure: @escaping @Sendable () -> [VolumeRoom.Part], tell: @escaping @Sendable (String) -> Void,
                log: @escaping @Sendable (String) -> Void, now: @escaping @Sendable () -> Date = { Date() }) {
        self.volume = volume
        self.file = file
        self.space = space
        self.measure = measure
        self.tell = tell
        self.log = log
        self.now = now
        low = VolumeRoom.kept(at: file)
    }

    /// Looked at now, and every `interval` from then on.
    public func start(every interval: Duration = .seconds(3600)) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func look() async {
        guard !looking, let said = space(volume) else { return }
        looking = true
        defer { looking = false }
        var room = VolumeRoom(free: said.free, total: said.total, parts: low?.parts ?? [], unlisted: low?.unlisted ?? 0, measured: low?.measured ?? now())
        if room.isWellAgain {
            guard low != nil else { return }
            low = nil
            try? FileManager.default.removeItem(at: file)
            log("volume: \(VolumeRoom.said(room.free)) of \(VolumeRoom.said(room.total)) free: no longer low")
            return
        }
        guard low != nil || room.isLow else { return }
        let news = low == nil
        if news || now().timeIntervalSince(room.measured) >= Self.measuredFor {
            let parts = await measuredApart()
            room = VolumeRoom(free: said.free, total: said.total, parts: parts, unlisted: said.total - said.free - parts.reduce(0) { $0 + $1.bytes },
                              measured: now())
        }
        low = room
        do { try room.write(to: file) } catch { log("volume: \(file.lastPathComponent) wasn't written, so this may be said again: \(error.localizedDescription)") }
        // The push's words go to the log as well.
        if news { tell(room.words) }
    }

    /// On a thread of its own, behind everything else: it waits on the disk for long.
    private func measuredApart() async -> [VolumeRoom.Part] {
        await withCheckedContinuation { done in
            let thread = Thread { [measure] in done.resume(returning: measure()) }
            thread.qualityOfService = .background
            thread.start()
        }
    }
}
