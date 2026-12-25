// The services a host injects into the client (the same shape as a portable
// host's platform services): a WebSocket the client drives by id, HTTP requests, a settings store for the saved computers,
// and — where the host has them — notifications, a home screen widget and
// SSH.
// Nothing else crosses the boundary; async methods suspend in the guest
// and the host answers when it has something.
//
// The client lives on the main actor, and so do the services it drives
// from there. HTTP is the exception: a request is the same from anywhere,
// and its answer is read off the main actor.

/// Where the client reads the services its host installed
/// (`installVisorServices`). Absent services are nil.
@MainActor
public enum VisorHost {
    public static var socket: (any VisorSocketService)?
    public static var http: (any VisorHTTPService)?
    public static var settings: (any VisorSettingsService)?
    public static var notifications: (any VisorNotificationService)?
    public static var widget: (any VisorWidgetService)?
    /// SSH, where the host has it (a Mac, an iPhone): a path to a server.
    public static var ssh: (any VisorSSHService)?
    /// The device's own networks, where the host tells them: which path
    /// fits where the device is, and when that changes.
    public static var network: (any VisorNetworkService)?
    /// Dictation, where the host has a microphone and a recognizer: a
    /// message spoken into the composer.
    public static var dictation: (any VisorDictationService)?
    /// What the device is called (its owner's name for it, where the host
    /// knows one): how the servers it reports to name it to their agents.
    public static var deviceName = ""
    /// The Visor app this is, as installed and running ("0.31 (8)"), and
    /// the system it runs on ("iOS", "macOS"): told to the servers it
    /// reports to, so each knows which builds are out there.
    public static var appVersion = ""
    public static var platformName = ""
    /// Whether the host can save a file where the person chooses (a save
    /// panel): not a sandboxed host that reads the files the person picks
    /// and writes none. An exported session is shared from there instead.
    public static var savesFiles = true
    /// Whether the host is a page in a browser, where what is kept can be
    /// read by the other pages of its site: it holds passwords only while
    /// the page is open, and keeps messages only when asked to
    /// (`VisorPreferences.keepsMessages`).
    public static var inBrowser = false
    /// What the host does to forget everything it keeps, where it can, and
    /// quit: Settings' Forget Everything (its keychain items, its computers
    /// and its settings). Nil where the host has none, as every host has
    /// today.
    public static var forgetEverything: (@MainActor () -> Void)?
}

/// Hands the client its services. An app calls this once, before it makes
/// a store; a host that carries the client somewhere else (a browser, an
/// Android app) installs its own.
@MainActor
public func installVisorServices(socket: any VisorSocketService, http: any VisorHTTPService, settings: any VisorSettingsService,
                                 notifications: (any VisorNotificationService)? = nil, widget: (any VisorWidgetService)? = nil,
                                 ssh: (any VisorSSHService)? = nil, network: (any VisorNetworkService)? = nil,
                                 dictation: (any VisorDictationService)? = nil, deviceName: String = "", appVersion: String = "",
                                 platformName: String = "") {
    VisorHost.socket = socket
    VisorHost.http = http
    VisorHost.settings = settings
    VisorHost.notifications = notifications
    VisorHost.widget = widget
    VisorHost.ssh = ssh
    VisorHost.network = network
    VisorHost.dictation = dictation
    VisorHost.deviceName = deviceName
    VisorHost.appVersion = appVersion
    VisorHost.platformName = platformName
}
