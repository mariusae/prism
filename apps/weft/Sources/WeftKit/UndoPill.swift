import SwiftUI

/// At the river's foot, a moment: what was just done, in a word and its
/// sign, and the arrow that takes it back. Whatever closes, removes or
/// deletes is done at once, and undone from here. The pill is one button:
/// nothing else is to be done with it. What it was done to is in what it
/// says when asked — by the pointer, or read aloud.
struct UndoPill: View {
    let store: GraphStore

    var body: some View {
        Group {
            if let offer = store.undoOffer {
                Button { withAnimation(.snappy(duration: 0.28)) { _ = store.takeUndo() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: offer.symbol).foregroundStyle(Color.inkSecondary)
                        Text(offer.word).foregroundStyle(Color.inkText).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "arrow.uturn.backward").foregroundStyle(Color.inkSecondary).padding(.leading, 6)
                    }
                    .font(Self.font.weight(.semibold))
                    .padding(.horizontal, 15)
                    .frame(height: Self.height)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .frame(maxWidth: 340)
                .accessibilityLabel("\(offer.said). Undo")
                #if os(macOS)
                .help("\(offer.said) — Undo (⌘Z)")
                #endif
                .id(offer.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: store.undoOffer?.id)
    }

    #if os(macOS)
    private static let font = Font.body, height: CGFloat = 34
    #else
    private static let font = Font.callout, height: CGFloat = 42
    #endif
}
