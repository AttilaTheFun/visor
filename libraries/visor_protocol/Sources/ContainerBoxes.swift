// The boxes a container's agents may make (docs/containers.md, "Boxes"), as
// the settings have it: where they are on its disk, and what of its files
// they see. None unless a person sets it.

public struct ContainerBoxes: Codable, Equatable, Sendable {
    /// The folder of the boxes in the container, each in one of its own.
    public var folder: String
    /// The container's folders a box sees, read-only.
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
        for path in [folder] + shown {
            guard Self.isPlain(path) else { return "“\(path)” isn't a folder a box can be given: a whole path, without “..” or a hidden folder." }
        }
        // What a box has of its own, over anything put there.
        for own in ["/tmp", "/var/tmp", "/var/lib", "/work", "/run", "/dev", "/proc", "/sys"] {
            for path in [folder] + shown where path == own || path.hasPrefix(own + "/") || own.hasPrefix(path + "/") && path == folder {
                return "“\(path)” can't be used: a box has \(own) of its own."
            }
        }
        if let over = shown.first(where: { folder == $0 || folder.hasPrefix($0 + "/") }) { return "The boxes' folder can't be in “\(over)”, which a box only reads." }
        return shown.count <= 32 ? nil : "At most 32 folders."
    }

    private static func isPlain(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count > 1 && path.utf8.count <= 100 && !path.contains("//") && !path.contains("/.") && !path.hasSuffix("/")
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
