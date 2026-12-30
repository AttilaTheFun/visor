extension ContainerBoxes {
    var json: JSONValue { .object(["folder": .string(folder), "shown": .array(shown.map(JSONValue.string))]) }

    init?(json: JSONValue) {
        guard let folder = json["folder"].string else { return nil }
        self.init(folder: folder, shown: (json["shown"].array ?? []).compactMap(\.string))
    }
}
