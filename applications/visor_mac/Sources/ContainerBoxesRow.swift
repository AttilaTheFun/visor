// The Sessions container's boxes, in Settings: whether its agents may make
// them, and which of its folders one sees.

import SwiftUI
import VisorProtocol

@MainActor
struct ContainerBoxesRow: View {
    var boxes: ContainerBoxes?
    var send: (ServerControlsChange) -> Void
    @State private var shown = ""
    @State private var problem: String?

    var body: some View {
        Toggle("Let agents make boxes", isOn: Binding(get: { boxes != nil }, set: { send(.boxes($0)) }))
            .accessibilityIdentifier("container-boxes")
        Text("A box is a set of processes in the container with files, users and a network of their own, for a program that has to be a whole system. "
             + "Visor makes it with rights that no agent has, and nothing in it gets them. Of the container's files it can write only its own folder's, all of which can be changed from inside it. What it uses counts as its session's memory. "
             + "While a box runs, updates and Restart When Idle wait for it, also when this is turned off meanwhile. A disk that ever had one is set aside, never deleted, when "
             + "another image or size takes its place: it's listed below then, with the room it takes.")
            .font(.caption).foregroundColor(.secondary)
        if let boxes {
            TextField("Folders a box sees, read-only", text: $shown)
                .accessibilityIdentifier("container-boxes-shown")
                .onSubmit { set(boxes) }
                .onAppear { shown = boxes.shown.joined(separator: " ") }
                .onChange(of: boxes.shown) { shown = boxes.shown.joined(separator: " ") }
            Text(problem ?? "Whole paths in the container, a space between them. A + before one shows what root owns in it as the box's own root's.")
                .font(.caption).foregroundColor(problem == nil ? .secondary : .red)
        }
    }

    private func set(_ boxes: ContainerBoxes) {
        var next = boxes
        next.shown = shown.split(separator: " ").map(String.init)
        problem = next.refusal
        if problem == nil, next != boxes { send(.boxes(shown: next.shown)) }
    }
}
