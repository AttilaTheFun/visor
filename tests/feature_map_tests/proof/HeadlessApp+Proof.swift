// A proof's picture of a screen held still: taken until two in a row are
// the same, as the proof's scripts took them before the driver (a caret's
// blink may keep any two from matching: then the last is kept), for as
// long as the proof gives a screen to settle (VISOR_PROOF_SETTLE_SECONDS:
// a slow simulator's sheets and turns outlast a fast one's).

import Foundation
import IsomerHeadless
import Testing

extension HeadlessApp {
    /// The proof's folder (HeadlessApp.picture's: ISOMER_PROOF, else the
    /// test's outputs' `proof`).
    static var proofFolder: URL {
        let environment = ProcessInfo.processInfo.environment
        return environment["ISOMER_PROOF"].map(URL.init(fileURLWithPath:))
            ?? environment["TEST_UNDECLARED_OUTPUTS_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent("proof") }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("isomer-proof")
    }

    /// How long a screen is given to hold still, in seconds: the test's
    /// VISOR_PROOF_SETTLE_SECONDS, else 5 (the twelve pictures a quarter of
    /// a second apart it was given before, on GitHub's Macs).
    static var settleSeconds: Double {
        guard let seconds = ProcessInfo.processInfo.environment["VISOR_PROOF_SETTLE_SECONDS"].flatMap({ Double($0) }),
              seconds > 0 else { return 5 }
        return seconds
    }

    /// Whether an iPhone's picture is of the home screen, not of Visor: the
    /// driver answers from an app the simulator has opened and not yet put
    /// in front, and the home screen under it holds as still as any (it was
    /// 0.108.1's `ios/phone/sessions`). Told by its size: the wallpaper is
    /// a photograph, 3.2 MB as a PNG; Visor's screens are under 0.9 MB. More
    /// than half of what this run's own home screen takes (proof_ios.sh
    /// pictures it before Visor opens, and looks at every picture again
    /// after), else of 3.2 MB.
    static func isHomeScreen(_ png: Data) -> Bool { png.count * 2 > homeScreenSize }

    static let homeScreenSize: Int = {
        let size = ProcessInfo.processInfo.environment["VISOR_PROOF_HOME_SCREEN_BYTES"].flatMap { Int($0) } ?? 0
        return size > 0 ? size : 3_200_000
    }()

    /// How long Visor must have been in front before an iPhone's picture is
    /// kept, in seconds: two in a row can match inside the opening
    /// animation, the screen's corners still turning, where the simulator is
    /// slow. Over 18 openings on a CI Mac, two still changed after 2 seconds
    /// (at 2.1 and 2.3), and all were still by 4.8.
    static let openingSeconds: Double = 5

    /// How long the simulator is given to put the app in front, in seconds.
    static let frontSeconds: Double = 120

    /// Pictures the screen as `name` (`device` as HeadlessApp.picture
    /// takes it), again until the picture is the same as the one before,
    /// for at most `budget` seconds: how many it took. On the iPhone that
    /// starts once Visor is in front (`isHomeScreen`), and none is kept
    /// for `openingSeconds` after. Records an issue
    /// when no picture comes, or none of Visor.
    @discardableResult
    func steadyPicture(_ name: String, device: String? = nil, within budget: Double = HeadlessApp.settleSeconds,
                       sourceLocation: SourceLocation = #_sourceLocation) throws -> Int {
        var deadline = ContinuousClock.now + .milliseconds(Int(budget * 1000))
        let front = ContinuousClock.now + .milliseconds(Int(Self.frontSeconds * 1000))
        var previous: Data?
        var opened: ContinuousClock.Instant?
        var attempt = 0
        repeat {
            attempt += 1
            guard let id = try picture(name, device: device) else {
                Issue.record("no picture of \(name): is the app headful, and its launcher one that takes pictures?",
                             sourceLocation: sourceLocation)
                return attempt
            }
            let picture = try Data(contentsOf: Self.proofFolder.appendingPathComponent("screens/\(id).png"))
            if id.hasPrefix("ios/"), Self.isHomeScreen(picture) {
                print("[proof] \(name): the home screen, Visor not in front yet")
                guard ContinuousClock.now < front else {
                    Issue.record("\(name): still the home screen after \(Self.frontSeconds) s", sourceLocation: sourceLocation)
                    return attempt
                }
                Thread.sleep(forTimeInterval: 0.25)
                deadline = ContinuousClock.now + .milliseconds(Int(budget * 1000))
                continue
            }
            let since = opened ?? ContinuousClock.now
            opened = since
            let open = !id.hasPrefix("ios/") || ContinuousClock.now - since >= .milliseconds(Int(Self.openingSeconds * 1000))
            if picture == previous, open { return attempt }
            previous = picture
            Thread.sleep(forTimeInterval: 0.25)
        } while ContinuousClock.now < deadline
        print("[proof] \(name): never the same twice in \(budget) s, the last picture kept")
        return attempt
    }
}
