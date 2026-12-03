// An interceptor that may come later: GitHub's or Anthropic's, when it
// couldn't be made at agent-proxy's start (its authority's key unreadable,
// as with a locked login keychain: VisorServer+PasswordUnreadable). It's
// made again every `retryEvery` until it can be, then put in place in the
// running relay, with no restart. Meanwhile the hosts it guards are taken
// and refused (the client's stream closed, each said in the log), never
// passed on as plain egress: GitHub's, so nothing reaches GitHub from a
// container without the gate. A host it doesn't guard (Anthropic's, whose
// credential a container never holds) stays plain egress until then.

import Foundation
import Synchronization
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public final class LateInterceptor<Interceptor: GitHubIntercepting>: GitHubIntercepting {
    /// Its name in the log ("github", "anthropic").
    public let name: String
    /// The hosts refused while there's no interceptor (port 443).
    public let guarded: Set<String>
    private let log: @Sendable (String) -> Void
    private let state = Mutex<(current: Interceptor?, retry: Task<Void, Never>?)>((nil, nil))

    public init(name: String, guarded: Set<String> = [], log: @escaping @Sendable (String) -> Void) {
        self.name = name
        self.guarded = guarded
        self.log = log
    }

    /// The interceptor in place now, if there is one.
    public var current: Interceptor? { state.withLock { $0.current } }

    /// `interceptor` in place from now on.
    public func install(_ interceptor: Interceptor) {
        state.withLock { $0.current = interceptor }
    }

    /// `make` asked again every `every` until it gives one, which is put in
    /// place (and said); none while one is in place.
    public func retry(every: Duration, make: @escaping @Sendable () -> Interceptor?) {
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                guard let self, !Task.isCancelled else { return }
                if self.current != nil { return }
                if let made = make() {
                    self.install(made)
                    self.log("\(self.name): its interceptor could be made now (the keychain reads again): in place, with no restart")
                    return
                }
            }
        }
        state.withLock {
            $0.retry?.cancel()
            $0.retry = task
        }
    }

    /// The retry stopped, and the interceptor in place given to `stopping`.
    public func stop(_ stopping: (Interceptor) -> Void) {
        let (current, retry) = state.withLock { ($0.current, $0.retry) }
        retry?.cancel()
        if let current { stopping(current) }
    }

    public func intercepts(_ destination: EgressProxy.Destination) -> Bool {
        if let current { return current.intercepts(destination) }
        return destination.port == 443 && guarded.contains(destination.host.lowercased())
    }

    public func adopt(_ client: Int32, host: String, caller: EgressProxy.Caller) {
        if let current {
            current.adopt(client, host: host, caller: caller)
            return
        }
        log("\(name): \(caller.lease) \(host) refused: its interceptor isn't there yet (its authority unreadable: the login keychain "
            + "locked?), and \(host) is never plain egress; tried again every 30 seconds")
        close(client)
    }
}
