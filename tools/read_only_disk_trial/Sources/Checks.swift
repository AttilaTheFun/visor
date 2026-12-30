// What //tools/read_only_disk_trial found, each check a PASS or FAIL line as it's made.

struct Checks {
    private(set) var passed: [String] = []
    private(set) var failed: [String] = []

    mutating func record(_ name: String, _ ok: Bool) {
        DiskTrial.say((ok ? "PASS: " : "FAIL: ") + name)
        if ok { passed.append(name) } else { failed.append(name) }
    }

    mutating func fail(_ name: String, _ why: String) { record("\(name): \(why)", false) }

    var summary: String {
        failed.isEmpty
            ? "all \(passed.count) checks PASSED"
            : "\(failed.count) of \(passed.count + failed.count) checks FAILED:\n  " + failed.joined(separator: "\n  ")
    }
}
