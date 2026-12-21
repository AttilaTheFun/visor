// Something dropped on the chat, as a file to attach. A file's URL first
// (a drag from the Finder, which keeps its name); else an image the drag
// only promises, as macOS's screenshot thumbnail does (the floating window
// after a screenshot: a file promise and no URL), written where the drop
// says and copied into a folder of its own under its own name, so it is
// attached as "Screenshot … .png". Before this a promise came through as no
// URL at all, and the drop did nothing.

import CoreTransferable
import Foundation
import VisorClient
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

struct DroppedFile: Transferable {
    let url: URL
    /// A copy of a promised file (a folder of its own), to remove once read.
    let isCopy: Bool

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in DroppedFile(url: url, isCopy: false) })
        FileRepresentation(importedContentType: .image) { received in
            // The received file is the drop's own, gone once this returns.
            let folder = ClientTemporaryFolder.url.appendingPathComponent("dropped-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return DroppedFile(url: copy, isCopy: true)
        }
    }

    /// The files as attachments, the copies removed once read.
    static func picked(_ files: [DroppedFile]) -> [PickedImage] {
        let picked = PickedImage.read(files.map(\.url))
        for file in files where file.isCopy {
            try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        }
        return picked
    }
}
