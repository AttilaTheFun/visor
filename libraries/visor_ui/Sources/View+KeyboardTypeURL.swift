import SwiftUI
import VisorClient
import VisorProtocol

extension View {
    /// The URL keyboard on iOS, and no capital put first on any phone, in its
    /// browser too; nothing on a Mac, which has neither.
    @ViewBuilder func keyboardTypeURL() -> some View {
        #if os(iOS)
        keyboardType(.URL).textInputAutocapitalization(.never)
        #elseif os(macOS)
        self
        #else
        textInputAutocapitalization(.never)
        #endif
    }
}
