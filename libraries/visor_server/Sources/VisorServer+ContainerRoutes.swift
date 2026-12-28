// Claude Code and Codex started by OpenRouter's Ori in the Sessions container
// (docs/containers.md, "Ori sessions"): where its image has Ori and this
// computer keeps an OpenRouter key. The agent has a placeholder for the key
// and agent-proxy's own address for OpenRouter, which puts the key on. The
// admin container has neither: agent-proxy refuses its requests.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// What an agent started by `route` in the container has in its
    /// environment: a placeholder for the key, and where OpenRouter is.
    nonisolated static func containerRouteEnvironment(_ route: AgentRoute) -> [String: String] {
        guard route == .ori else { return [:] }
        return ["OPENROUTER_API_KEY": "visor-agent-proxy", "ORI_OPENROUTER_BASE_URL": "http://openrouter.agent.internal"]
    }

    /// Why `agent` can't be started by `route` in `placed`, or nil. Asks the
    /// container whether its image has the route's program, which starts it.
    func containerRouteRefusal(_ route: AgentRoute, _ agent: AgentKind, in placed: PlacedContainer) async -> AgentJobRefusal? {
        let title = route.title(of: agent)
        guard placed == .sessions, AgentRoute.known.contains(route), let container = sessionsContainer else {
            return AgentJobRefusal("\(title) can't run in \(placed.named).")
        }
        guard await container.hasOpenRouterKey() else {
            return AgentJobRefusal("\(title) needs an OpenRouter key: add one in Settings › Sessions Container on the Mac.")
        }
        do {
            let ran = try await container.run(Self.routeVersion(route))
            guard ran.status == 0 else { return AgentJobRefusal("\(title) can't run in \(placed.named): its image doesn't have \(route.rawValue).") }
            return nil
        } catch {
            let why = (error as? AgentJobRefusal)?.reason ?? (error as? LocalizedError)?.errorDescription ?? "\(error)"
            return AgentJobRefusal("\(placed.Named) couldn't be asked whether it has \(route.rawValue): \(why)")
        }
    }

    private nonisolated static func routeVersion(_ route: AgentRoute) -> ContainerCommand {
        ContainerCommand(arguments: [route.rawValue, "--version"], limit: .seconds(30))
    }

    /// How long after the container couldn't be asked a look at its status
    /// asks it again.
    nonisolated static let containerRoutesRetry: TimeInterval = 120

    /// The routes to offer in the container as `status` has it: those it
    /// was last found to have, while a key is kept. Asked about in the
    /// background when it runs and hasn't been since it started.
    func offeredContainerRoutes(_ status: ContainerStatus) async -> [String: [AgentRouteCatalog]] {
        guard status.enabled, let container = sessionsContainer, await container.hasOpenRouterKey() else { return [:] }
        if status.state == .running, containerRoutes == nil || containerRoutes?.since != status.since, containerRoutesAsking == nil,
           !couldNotAskRoutes(since: status.since) {
            containerRoutesAsking = Task { [weak self] in
                await self?.refreshContainerRoutes()
                self?.containerRoutesAsking = nil
            }
        }
        return Dictionary(uniqueKeysWithValues: (containerRoutes?.catalogs ?? [:]).map { ($0.key.rawValue, $0.value) })
    }

    private func couldNotAskRoutes(since: Double?) -> Bool {
        guard let failed = containerRoutesFailed, failed.since == since else { return false }
        return abs(Date().timeIntervalSince(failed.at)) < Self.containerRoutesRetry
    }

    /// OpenRouter's public list of models: held an hour, and the one before
    /// kept while it can't be had.
    func openRouterList() async -> OpenRouterLists? {
        if let held = openRouterModels, abs(Date().timeIntervalSince(held.had)) < 60 * 60 { return held.lists }
        let fetch = fetchOpenRouter
        async let models = fetch(OpenRouterModels.address)
        async let endpoints = fetch(OpenRouterModels.keepingNothingAddress)
        guard let every = await models.flatMap({ OpenRouterModels($0) }) else {
            _ = await endpoints
            return openRouterModels?.lists
        }
        let contained = await endpoints.flatMap { every.keepingNothing($0) }
        let lists = OpenRouterLists(every: every, contained: contained ?? every)
        // Without its other half, asked again next time.
        if contained != nil { openRouterModels = (lists, Date()) }
        return lists
    }

    /// Asks the container, only while it runs, which routes its image has
    /// and each agent's models by them.
    func refreshContainerRoutes() async {
        guard let container = sessionsContainer, let sessions = container.sharedFolders.first,
              await container.hasOpenRouterKey() else { return }
        let status = await container.status()
        guard status.enabled, status.state == .running else { return }
        var catalogs: [AgentKind: [AgentRouteCatalog]] = [:]
        var askedCodex = containerRoutes?.askedCodex
        for route in AgentRoute.known {
            guard let ran = try? await container.run(Self.routeVersion(route)) else {
                containerRoutesFailed = (Date(), status.since)
                return
            }
            guard ran.status == 0 else { continue }
            for agent in Self.containerAgents {
                let before = containerRoutes?.answers[agent]?.first { $0.route == route }
                if agent == .codex {
                    if let before, !before.models.isEmpty, containerRoutes?.image == status.image, let askedCodex,
                       abs(Date().timeIntervalSince(askedCodex)) < ContainerRoutes.codexStands {
                        catalogs[agent, default: []].append(before)
                        continue
                    }
                    askedCodex = Date()
                    makeContainerCodexFolder(in: container, sessions: sessions)
                }
                let question = RouteModels.question(agent, by: route)
                let command = ContainerCommand(arguments: question.arguments,
                                               environment: Self.containerAgentEnvironment(agent, sessions: sessions, by: route),
                                               input: question.input, limit: .seconds(60),
                                               answered: { RouteModels.answer(agent, by: route, inOutput: $0) != nil })
                let answer = (try? await container.run(command)).flatMap { RouteModels.answer(agent, by: route, inOutput: $0.text) }
                // Offered without an answer too, with the models known
                // before, if any: starting it says what's wrong.
                catalogs[agent, default: []].append(answer.flatMap { $0.models.isEmpty ? nil : $0 } ?? before ?? AgentRouteCatalog(route: route))
            }
        }
        let list = catalogs.isEmpty ? nil : await openRouterList()?.contained
        let offered = Dictionary(uniqueKeysWithValues: catalogs.map { agent, answers in
            (agent, answers.map { OpenRouterModels.dressed($0, of: agent, with: list) })
        })
        containerRoutesFailed = nil
        containerRoutes = ContainerRoutes(catalogs: offered, answers: catalogs, since: status.since, image: status.image, askedCodex: askedCodex)
    }
}
