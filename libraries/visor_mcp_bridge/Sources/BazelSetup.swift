import Foundation

/// `visor-agent-host bazel-setup [<lines> [<needed>]]`: Bazel made to work in a
/// container, run as it boots, once agent-proxy's authorities are in the
/// system's trust. Bazel's own Java has a list of its own and refused every
/// download through agent-proxy; its trust store is made here of the
/// system's (the public authorities and agent-proxy's). `<lines>` are the
/// computer's own for Bazel (ContainerSettings.bazelrc), left out where the
/// image's /etc/bazel.bazelrc hasn't the line `<needed>` (.bazelrcNeeds).
///
/// Both go in /etc/visor/bazelrc, which the system's bazelrc is made to
/// import: a repository's and a person's come after it and win.
enum BazelSetup {
    static let trustStore = "/etc/visor/cacerts.jks"
    static let bazelrc = "/etc/visor/bazelrc"
    static let hook = "try-import /etc/visor/bazelrc"

    /// Sets it up under `root` ("" but in a test): what couldn't be done,
    /// nil when all was. Without a store the rest is done all the same, and
    /// Bazel goes on with its own list.
    static func run(lines: String, needed: String = "", root: String = "", now: Date = Date()) -> String? {
        let bundle = (try? String(contentsOfFile: root + "/etc/ssl/certs/ca-certificates.crt", encoding: .utf8)) ?? ""
        let certificates = JavaTrustStore.certificates(in: bundle)
        var ours = "# Made by Visor each time the container starts.\n"
        var problem: String?
        do {
            try FileManager.default.createDirectory(atPath: root + "/etc/visor", withIntermediateDirectories: true)
            if certificates.isEmpty {
                problem = "no certificates in /etc/ssl/certs/ca-certificates.crt for Bazel's trust store"
            } else {
                try JavaTrustStore.store(of: certificates, date: now).write(to: URL(fileURLWithPath: root + trustStore), options: .atomic)
                ours += "startup --host_jvm_args=-Djavax.net.ssl.trustStore=\(trustStore)\n"
            }
            let system = root + "/etc/bazel.bazelrc"
            let text = (try? String(contentsOfFile: system, encoding: .utf8)) ?? ""
            let has = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if !lines.isEmpty {
                if needed.isEmpty || has.contains(needed) {
                    ours += lines.hasSuffix("\n") ? lines : lines + "\n"
                } else {
                    let missing = "the settings' lines for Bazel are left out: /etc/bazel.bazelrc hasn't the line they need (\(needed))"
                    problem = problem.map { $0 + "; " + missing } ?? missing
                }
            }
            try Data(ours.utf8).write(to: URL(fileURLWithPath: root + bazelrc), options: .atomic)
            if !has.contains(hook) {
                let whole = text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + hook + "\n"
                try Data(whole.utf8).write(to: URL(fileURLWithPath: system), options: .atomic)
            }
        } catch {
            return error.localizedDescription
        }
        return problem
    }
}
