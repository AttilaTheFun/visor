// The Mac proof's look at the screen (tools/ci/proof_mac.sh, which compiles
// it with the Xcode's swiftc).
//
//   mac_windows screen      the main screen's size in points: "1920 by 1200"
//   mac_windows <pid>       the frame of the process's largest window at the
//                           normal level, as `screencapture -R` takes it
//                           ("x,y,width,height"); nothing when it has none
//   mac_windows <pid> number  that window's number, as `screencapture -l`
//                           takes it
//   mac_windows <pid> seen  for a log, when a picture failed: each of its
//                           windows, on the screen or not, without its
//                           title, and how many windows others have
//   mac_windows blank <png>  whether one colour covers nearly all of the
//                           picture, as an undrawn window's does: "yes" or
//                           "no"
//
// From CoreGraphics' window list, whose owners and frames need no
// permission.

import AppKit

/// The windows at the normal level of the process asked for.
func windows(of process: Int) -> [(number: Int, frame: CGRect)] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.compactMap { window in
        guard window[kCGWindowOwnerPID as String] as? Int == process, window[kCGWindowLayer as String] as? Int == 0,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), let number = window[kCGWindowNumber as String] as? Int else { return nil }
        return (number, frame)
    }
}

/// The process's windows wherever they are, and how many others have.
func seen(of process: Int) -> String {
    let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let own = all.filter { $0[kCGWindowOwnerPID as String] as? Int == process }
    let lines = own.map { window in
        let frame = (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
        func said(_ key: CFString) -> String { (window[key as String] as? NSNumber)?.stringValue ?? "?" }
        return "window \(said(kCGWindowNumber)): level \(said(kCGWindowLayer)), "
            + "\(window[kCGWindowIsOnscreen as String] as? Bool == true ? "on" : "not on") the screen, alpha \(said(kCGWindowAlpha)), "
            + "\(Int(frame.width))x\(Int(frame.height)) at \(Int(frame.minX)),\(Int(frame.minY))"
    }
    return (["\(own.count) windows of the app, \(all.count - own.count) of others"] + lines).joined(separator: "\n")
}

/// Whether one colour covers 95% of the picture's solid pixels or more; nil
/// when it can't be read. A window that isn't drawn still has its three
/// buttons and its corners (over 99% one colour); the emptiest real screen,
/// the sessions list with no chat open, is 75%.
func isBlank(_ path: String) -> Bool? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let (width, height) = (image.width, image.height)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return nil }
    var counts: [UInt32: Int] = [:], solid = 0
    for pixel in stride(from: 0, to: pixels.count, by: 4) where pixels[pixel + 3] == 255 {
        counts[UInt32(pixels[pixel]) << 16 | UInt32(pixels[pixel + 1]) << 8 | UInt32(pixels[pixel + 2]), default: 0] += 1
        solid += 1
    }
    return (counts.values.max() ?? 0) * 100 >= solid * 95
}

let argument = CommandLine.arguments.dropFirst().first ?? ""
if argument == "screen" {
    guard let frame = NSScreen.main?.frame else {
        FileHandle.standardError.write(Data("mac_windows: no screen\n".utf8))
        exit(1)
    }
    print("\(Int(frame.width)) by \(Int(frame.height))")
} else if argument == "blank", let path = CommandLine.arguments.dropFirst(2).first {
    guard let blank = isBlank(path) else {
        FileHandle.standardError.write(Data("mac_windows: the picture can't be read\n".utf8))
        exit(1)
    }
    print(blank ? "yes" : "no")
} else if let process = Int(argument), CommandLine.arguments.dropFirst(2).first == "seen" {
    print(seen(of: process))
} else if let process = Int(argument) {
    let largest = windows(of: process).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    guard let (number, frame) = largest else { exit(0) }
    let asked = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
    print(asked == "number" ? "\(number)" : "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))")
} else {
    FileHandle.standardError.write(Data("usage: mac_windows screen|blank <png>|<pid> [number|seen]\n".utf8))
    exit(2)
}
