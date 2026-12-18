// Who a native session's agent commits and pushes as: by default the bot
// the computer's agents file names (`agents/<kind>.env`: GIT_AUTHOR_*,
// GIT_COMMITTER_*, and a credential helper in GIT_CONFIG_*), or, for a
// session set to act as the owner (`SessionInfo.actsAsOwner`), this
// computer's own user: its git config, and gh for its credentials, with
// none of that file's git settings in its agent's environment. Set by
// `POST /api/sessions/<id>/git-identity {"text": "owner" | "bot"}`; it
// takes effect at the agent's next start. A container's agents commit as
// the gate's bot whatever it says (VisorServer+ContainerGitIdentity).

import Foundation
import VisorProtocol

extension VisorServer {
    /// Whether `name` is one of git's (or gh's) settings an owner's session
    /// never takes from the agents file: who commits, the config it adds
    /// (where its credential helper is), and a GitHub token.
    nonisolated static func isGitIdentitySetting(_ name: String) -> Bool {
        let upper = name.uppercased()
        return upper.hasPrefix("GIT_AUTHOR_") || upper.hasPrefix("GIT_COMMITTER_") || upper.hasPrefix("GIT_CONFIG_")
            || upper == "GIT_CONFIG_PARAMETERS" || upper == "GH_TOKEN" || upper == "GITHUB_TOKEN"
    }

    /// The agents file's settings for `info`'s agent: all of them, or, for
    /// a session acting as the owner, all but git's identity's.
    nonisolated static func agentFileEnvironment(_ file: [String: String], for info: SessionInfo) -> [String: String] {
        guard info.actsAsOwner == true else { return file }
        return file.filter { !isGitIdentitySetting($0.key) }
    }

    /// Sets whether `record` acts as the owner: kept, told to its clients,
    /// and said on it. Its agent's next start takes it.
    func setActsAsOwner(_ record: SessionRecord, _ owner: Bool) {
        guard (record.info.actsAsOwner == true) != owner else { return }
        record.info.actsAsOwner = owner ? true : nil
        Self.log("\(record.info.title) (\(record.info.id)) commits as \(owner ? "this computer's own user" : "the agents file's bot") from its agent's next start")
        saveArchiveNow()
        broadcastSessions()
    }

    /// `POST /api/sessions/<id>/git-identity {"text": "owner" | "bot"}`.
    func restSetGitIdentity(_ call: RESTCall) -> HTTPResponse {
        guard let record = session(call.parts[1]) else { return HTTPResponse(404, Envelope.error("No such session").encoded()) }
        guard let asked = call.body.text, ["owner", "bot"].contains(asked) else {
            return HTTPResponse(400, Envelope.error("Say `text`: \"owner\" or \"bot\".").encoded())
        }
        setActsAsOwner(record, asked == "owner")
        return .json(Envelope.sessions([record.info]).encoded())
    }
}
