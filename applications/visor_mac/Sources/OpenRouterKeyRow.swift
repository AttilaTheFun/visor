// Settings › Sessions Container's OpenRouter: the owner's key typed or
// removed, and what it has spent (OwnerOpenRouter). On this Mac alone: it
// goes straight to the keychain, over no API, so no other device can send
// or read one.

import SwiftUI
import VisorAgentProxyHost

@MainActor
struct OpenRouterKeyRow: View {
    @State private var standing: OwnerOpenRouter.Standing?
    @State private var typed = ""
    @State private var problem: String?
    @State private var busy = false

    private var isKept: Bool { standing != nil && standing != OwnerOpenRouter.Standing.none }

    var body: some View {
        VStack(alignment: .leading) {
            HStack(alignment: .firstTextBaseline) {
                Text(words).fixedSize(horizontal: false, vertical: true).foregroundColor(inTrouble ? .red : .primary)
                    .accessibilityIdentifier("openrouter-standing")
                Spacer()
                if isKept {
                    Button("Remove") { remove() }.disabled(busy).accessibilityIdentifier("openrouter-key-remove")
                }
            }
            if case .kept(let status) = standing, status.limit == nil {
                Text(OpenRouterKeyStatus.noLimit).font(.caption).foregroundColor(.orange).accessibilityIdentifier("openrouter-no-limit")
            }
            HStack {
                SecureField("OpenRouter key", text: $typed, prompt: Text(isKept ? "Paste a new one to replace it" : "sk-or-…"))
                    .onSubmit { save() }
                    .accessibilityIdentifier("openrouter-key")
                Button("Save") { save() }.disabled(busy || typed.isEmpty).accessibilityIdentifier("openrouter-key-save")
            }
            if let problem { Text(problem).font(.caption).foregroundColor(.red).accessibilityIdentifier("openrouter-key-problem") }
            Text("Optional. For Ori Claude and Ori Codex in the Sessions container. Any agent there can spend with this key without asking, "
                 + "so make one for this alone and set its spending limit at openrouter.ai. It stays in this Mac's keychain; agents never see it.")
                .font(.caption).foregroundColor(.secondary)
            Text("Open models run there only at providers that keep nothing they're sent, and no model at one that trains on it. For Ori directly "
                 + "on this Mac, only your OpenRouter account decides: Zero Data Retention, at openrouter.ai/settings/privacy.")
                .font(.caption).foregroundColor(.secondary)
        }
        .task {
            while !Task.isCancelled {
                standing = await OwnerOpenRouter.standing()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private var inTrouble: Bool {
        if case .trouble = standing { true } else { false }
    }

    private var words: String {
        switch standing {
        case nil: "OpenRouter"
        case .some(.none): "OpenRouter: no key"
        case .kept(let status): "OpenRouter: \(status.words)"
        case .trouble(let why): "OpenRouter: \(why)"
        }
    }

    private func save() {
        guard !busy, !typed.isEmpty else { return }
        busy = true
        let key = typed
        typed = ""
        Task {
            do throws(OpenRouterKeyStatus.Refusal) {
                try await OwnerOpenRouter.keep(key)
                problem = nil
            } catch {
                problem = error.description
            }
            standing = await OwnerOpenRouter.standing()
            busy = false
        }
    }

    private func remove() {
        busy = true
        problem = OwnerOpenRouter.remove() ? nil : "The keychain didn't remove the key."
        Task {
            standing = await OwnerOpenRouter.standing()
            busy = false
        }
    }
}
