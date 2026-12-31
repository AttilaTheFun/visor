/// The format of what the server keeps in its data folder and an older build
/// would read: the sessions' store (server.sqlite: its schema, and each
/// session's JSON), settings.json, and the smaller files StateFormatTests
/// lists. A release's builds.json says it of the Mac app (`stateFormat`,
/// tools/ci/sign_builds.sh), and Shireworks reads it there before it puts an
/// older build back: it does so only between builds of the same format, or
/// with the older one's state restored.
public enum StateFormat {
    /// Raised, in the same change, by anything an older build would misread
    /// or refuse: a migration of the store, a file renamed or rewritten, a
    /// field whose meaning changed, or one that has to be there.
    ///
    /// And by a new optional field if passing over it, or losing it, would
    /// give anyone more access, or lose something the person set to protect
    /// data. An older build passes over a field it doesn't know, and drops it
    /// for good when it next writes the file: an MCP entry's list of the
    /// sessions it is for, say, and the entry is every session's from then
    /// on. Any other new optional field doesn't raise it.
    ///
    /// The first is 2: a build that says no format counts as 1, and those
    /// before 0.118 differ among themselves in just such fields.
    ///
    /// tools/ci/sign_builds.sh reads the number from this line.
    public static let current = 2
}
