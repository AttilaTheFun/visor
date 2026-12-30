// A step of //tools/read_only_disk_trial that couldn't be taken.

struct TrialError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
