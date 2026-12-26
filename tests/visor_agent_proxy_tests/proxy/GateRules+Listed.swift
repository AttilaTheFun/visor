// Rules with dispatches listed, as a gate.json lists them, for the gate's
// tests: the standard rules start no workflow.

@testable import VisorAgentProxy

extension GateRules {
    /// The standard rules, with Visor's ci.yml listed for main and branches.
    static let listed: GateRules = {
        var rules = GateRules.standard
        rules.mainDispatch = MainDispatch(perHour: 4, workflows: [
            "AttilaTheFun/visor:.github/workflows/ci.yml": ["run": ["verify", "prerelease", "release"]],
        ])
        rules.branchDispatch = BranchDispatch(workflows: ["AttilaTheFun/visor:.github/workflows/ci.yml": ["run": ["verify"]]])
        return rules
    }()
}
