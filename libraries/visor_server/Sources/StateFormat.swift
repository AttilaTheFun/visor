/// The format of what the server keeps in its data folder: the sessions'
/// store (server.sqlite: its schema, and each session's JSON) and
/// settings.json. A release's builds.json says it of the Mac app
/// (`stateFormat`, tools/ci/sign_builds.sh), and Shireworks reads it there
/// before it puts an older build back: it does so only between builds of
/// the same format, or with the older one's state restored.
public enum StateFormat {
    /// Raised, in the same change, by anything an older build would misread
    /// or refuse: a migration of the store, a file renamed or rewritten, a
    /// field whose meaning changed, or one that has to be there. Not by a new
    /// optional field, which an older build passes over (and drops when it
    /// writes the session or the settings again).
    /// tools/ci/sign_builds.sh reads the number from this line.
    public static let current = 1
}
