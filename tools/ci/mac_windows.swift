// The Mac proof's look at the screen (tools/ci/proof_mac.sh, which compiles
// it with the Xcode's swiftc).
//
//   mac_windows screen      the main screen's size in points: "1920 by 1200"
//   mac_windows <pid>       the frame of the process's largest window at the
//                           normal level, as `screencapture -R` takes it
//                           ("x,y,width,height"); nothing when it has none
//
// From CoreGraphics' window list, whose owners and frames need no
// permission.

import AppKit

/// A window at the normal level, of the process asked for.
func frames(of process: Int) -> [CGRect] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.compactMap { window in
        guard window[kCGWindowOwnerPID as String] as? Int == process, window[kCGWindowLayer as String] as? Int == 0,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }
}

let argument = CommandLine.arguments.dropFirst().first ?? ""
if argument == "screen" {
    guard let frame = NSScreen.main?.frame else {
        FileHandle.standardError.write(Data("mac_windows: no screen\n".utf8))
        exit(1)
    }
    print("\(Int(frame.width)) by \(Int(frame.height))")
} else if let process = Int(argument) {
    guard let frame = frames(of: process).max(by: { $0.width * $0.height < $1.width * $1.height }) else { exit(0) }
    print("\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))")
} else {
    FileHandle.standardError.write(Data("usage: mac_windows screen|<pid>\n".utf8))
    exit(2)
}
