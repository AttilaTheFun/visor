// The copies of images that no container starts from any more (OldTemplate)
// removed without being asked, once the images in use have been so for a day:
// 60 GB and more each release otherwise. Kept: the copies in use and those in
// use just before them, for going back, and any that a container's disk or
// one set aside was made from. Where one of these can't be told, nothing goes.

import Foundation

public actor OldTemplateSweep {
    /// A container, as set.
    public struct Container: Sendable {
        /// Its folder's name (`sessions`, `admin`).
        public var folder: String
        public var enabled: Bool
        /// Nil while it can't be told.
        public var image: ImageDigest?
        public var gib: Int

        public init(folder: String, enabled: Bool, image: ImageDigest?, gib: Int) {
            self.folder = folder
            self.enabled = enabled
            self.image = image
            self.gib = gib
        }
    }

    private let layout: ContainerLayout
    private let containers: @Sendable () -> [Container]
    private let log: @Sendable (String) -> Void
    private let now: @Sendable () -> Date
    private let remove: @Sendable (URL) throws -> Void
    private var loop: Task<Void, Never>?
    /// How long the images in use have been so before an old copy goes.
    static let after: TimeInterval = 24 * 3600

    public init(layout: ContainerLayout, containers: @escaping @Sendable () -> [Container], log: @escaping @Sendable (String) -> Void,
                now: @escaping @Sendable () -> Date = { Date() },
                remove: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.remove = remove
        self.layout = layout
        self.containers = containers
        self.log = log
        self.now = now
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
        // In its turn: no container is being given its files meanwhile.
        try? await AssetTurns.shared.run(layout.root.path) { [layout, containers, now, remove, log] in
            for old in Self.unneeded(layout, containers(), now()) {
                // Two of one image and size, one from before 0.114, differ by their folder alone.
                let name = old.file.lastPathComponent + (old.isJournaled(in: layout) ? " (with a journal)" : " (without a journal)"), size = VolumeRoom.said(old.allocatedBytes)
                do {
                    try remove(old.file)
                    log("container: removed the copy \(name) of an earlier image, which nothing needs any more (up to \(size))")
                } catch {
                    log("container: the copy \(name) of an earlier image wasn't removed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Those that may go now.
    private static func unneeded(_ layout: ContainerLayout, _ containers: [Container], _ now: Date) -> [OldTemplate] {
        guard FileManager.default.fileExists(atPath: layout.templates.path) else { return [] }
        var used: [(image: ImageDigest, gib: Int)] = []
        for container in containers {
            guard let image = container.image else { return [] }
            used.append((image, container.gib))
        }
        let names = Set(used.map { layout.template(image: $0.image, gib: UInt64($0.gib)).lastPathComponent })
        let use = Self.use(layout, names, now)
        guard now.timeIntervalSince(use.since) >= after else { return [] }
        for container in containers {
            let own = ContainerLayout(root: layout.root, container: container.folder)
            guard own.disksAreKnown else { return [] }
            let disk = RootfsRecord.read(own.rootfsRecord)
            // It has started on the image it's set to, or it isn't settled yet.
            if container.enabled, disk?.image != container.image?.value || disk?.gib != container.gib { return [] }
            if let disk, let image = ImageDigest(disk.image) { used.append((image, disk.gib)) }
        }
        return layout.oldTemplates(besides: used).filter { !($0.isJournaled(in: layout) && use.before.contains($0.file.lastPathComponent)) }
    }

    /// The use kept, brought up to `names`.
    private static func use(_ layout: ContainerLayout, _ names: Set<String>, _ now: Date) -> TemplateUse {
        let file = layout.templates.appendingPathComponent("in-use.json")
        let kept = TemplateUse.read(file)
        if let kept, kept.names == names, kept.since <= now { return kept }
        var before = kept?.names ?? newest(layout, besides: names)
        // One container's image changed soon after the other's: both ways back stay.
        if let kept, now.timeIntervalSince(kept.since) < after { before.formUnion(kept.before) }
        let next = TemplateUse(names: names, before: before.subtracting(names), since: now)
        // Unwritten, it's as new at the next look: nothing goes.
        try? next.write(file)
        return next
    }

    /// The last one unpacked but `names`: what was in use before, as far as can be told the first time.
    private static func newest(_ layout: ContainerLayout, besides names: Set<String>) -> Set<String> {
        let others = layout.oldTemplates(besides: []).filter { $0.isJournaled(in: layout) && !names.contains($0.file.lastPathComponent) }
        func made(_ one: OldTemplate) -> Date { (try? FileManager.default.attributesOfItem(atPath: one.file.path)[.modificationDate] as? Date) ?? .distantPast }
        return Set(others.max { made($0) < made($1) }.map { [$0.file.lastPathComponent] } ?? [])
    }
}
