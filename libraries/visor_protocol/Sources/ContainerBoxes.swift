// The boxes a container's agents may make (docs/containers.md, "Boxes"), as
// the settings have it: where they are on its disk, and what of its files
// they see. None unless a person sets it.

public struct ContainerBoxes: Codable, Equatable, Sendable {
    /// The folder of the boxes in the container, each in one of its own.
    public var folder: String
    /// The container's folders a box sees, read-only: no other folder of the
    /// container's can be written from in it but its own. With a `+` before
    /// one, what root owns in it is the box's root's there.
    public var shown: [String]

    public static let defaultFolder = "/var/boxes"
    /// The programs, their libraries and settings.
    public static let defaultShown = ["/usr", "/etc"]

    public init(folder: String = ContainerBoxes.defaultFolder, shown: [String] = ContainerBoxes.defaultShown) {
        self.folder = folder
        self.shown = shown
    }

    /// Why it can't be; nil when it can.
    public var refusal: String? {
        let shown = shown.map { $0.hasPrefix("+") ? String($0.dropFirst()) : $0 }
        for path in [folder] + shown {
            guard Self.isPlain(path) else { return "“\(path)” isn't a folder a box can be given: a whole path, without “.” or “..” in it." }
        }
        guard Set(shown).count == shown.count else { return "A folder is there twice." }
        // The one folder a box can write in: anything with the container's
        // root as its owner can be changed there from inside the box.
        for kept in ["/usr", "/etc", "/bin", "/sbin", "/lib", "/boot", "/opt", "/root", "/home", "/Volumes"] where folder == kept || folder.hasPrefix(kept + "/") {
            return "The boxes' folder can't be in \(kept): a box can write in it."
        }
        // The home has the agents' sign-ins; a folder in it can be named.
        if shown.contains("/root") { return "A box can't be shown /root, which has the agents' sign-ins." }
        // What a box has of its own, over anything put there.
        for own in ["/tmp", "/var/tmp", "/var/lib", "/work", "/run", "/dev", "/proc", "/sys", "/bin", "/sbin", "/lib"] {
            for path in [folder] + shown where path == own || path.hasPrefix(own + "/") || own.hasPrefix(path + "/") {
                return "“\(path)” can't be used: a box has \(own) of its own."
            }
        }
        if let over = shown.first(where: { folder == $0 || folder.hasPrefix($0 + "/") }) { return "The boxes' folder can't be in “\(over)”, which a box only reads." }
        return shown.count <= 32 ? nil : "At most 32 folders."
    }

    private static func isPlain(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count > 1 && path.utf8.count <= 100 && !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().contains { ["", ".", ".."].contains($0) }
            && path.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7f }
    }

    enum CodingKeys: String, CodingKey { case folder, shown }

    // A part missing reads as its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? Self.defaultFolder
        shown = try c.decodeIfPresent([String].self, forKey: .shown) ?? Self.defaultShown
    }
}
