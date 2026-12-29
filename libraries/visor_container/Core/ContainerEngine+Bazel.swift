// Bazel in the container (docs/containers.md, "Bazel"): its Java's trust
// store made of the system's, agent-proxy's authorities in it, and the
// settings' own lines for it, by Visor's program there (BazelSetup) once it
// is booted. A container that couldn't have it runs all the same.

import Foundation

extension ContainerEngine {
    static let agentHost = toolsInGuest + "/visor-agent-host"

    func setUpBazel(_ machine: any ContainerMachine, _ layout: ContainerLayout, lines: String?, needed: String?) async {
        let spec = ContainerProcessSpec(id: "bazel-\(generation)", arguments: [Self.agentHost, "bazel-setup"] + (lines.map { [$0] + (needed.map { [$0] } ?? []) } ?? []),
                                        log: layout.log(process: "bazel-setup"))
        let status = try? await Self.run(machine.exec(spec), within: context.checkTimeout)
        if status != 0 {
            context.log("container: Bazel isn't set up in it (bazel-setup "
                        + ((status ?? nil).map { "ended \($0)" } ?? "didn't run, or not within \(context.checkTimeout)") + "): its downloads may be refused, or the settings' lines for it be left out (its log says which)")
        }
    }
}
