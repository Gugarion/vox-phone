import SwiftUI

/// The eight session colors, indexed by `SessionColor.index(for:)`.
enum SessionPalette {
    static let colors: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .brown]

    static func color(for name: String) -> Color { colors[SessionColor.index(for: name)] }
}

/// The sessions in a row at the top of the conversation: each in its color, a dot for unheard answers, the start
/// time when two share a name. Tapping one picks it, for the screen and for the Talk action.
struct SessionRow: View {
    @EnvironmentObject private var phone: PhoneStore

    var body: some View {
        let sessions = SessionRules.ordered(phone.sessions)
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if sessions.isEmpty {
                        Text(phone.problem ?? "No sessions on the PC.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(sessions) { s in
                        chip(s, label: SessionRules.label(s, among: phone.sessions)).id(s.id)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .onAppear { if let id = phone.selectedID { proxy.scrollTo(id) } }
            .onChange(of: phone.selectedID) { _, id in
                if let id { withAnimation { proxy.scrollTo(id) } }
            }
        }
    }

    private func chip(_ s: PhoneSession, label: String) -> some View {
        let color = SessionPalette.color(for: s.name.isEmpty ? s.key : s.name)
        let picked = s.id == phone.selectedID
        return Button {
            phone.select(s)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(label).lineLimit(1)
                if s.state == "reconnecting" {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.caption2)
                }
                if s.unheard > 0 {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                        .accessibilityLabel("\(s.unheard) unheard")
                }
            }
            .font(.callout.weight(picked ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(color.opacity(picked ? 0.25 : 0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(picked ? color : .clear, lineWidth: 1.5))
            .opacity(s.isOpen ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}
