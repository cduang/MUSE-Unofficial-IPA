import SwiftUI

enum AppTheme {
    static let accent = Color(red: 0.38, green: 0.34, blue: 0.92)
    static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.16, green: 0.13, blue: 0.38),
            Color(red: 0.35, green: 0.28, blue: 0.85),
            Color(red: 0.55, green: 0.35, blue: 0.95),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let cardRadius: CGFloat = 20

    static func quotaColor(remainingPercent: Int) -> Color {
        switch remainingPercent {
        case ..<10: return .red
        case ..<30: return .orange
        default: return accent
        }
    }
}

/// 四角星标记，和 App 图标一致的图形语言。
struct SparkMark: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) / 2
        let w = r * 0.26
        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - r))
        path.addLine(to: CGPoint(x: cx + w, y: cy - w))
        path.addLine(to: CGPoint(x: cx + r, y: cy))
        path.addLine(to: CGPoint(x: cx + w, y: cy + w))
        path.addLine(to: CGPoint(x: cx, y: cy + r))
        path.addLine(to: CGPoint(x: cx - w, y: cy + w))
        path.addLine(to: CGPoint(x: cx - r, y: cy))
        path.addLine(to: CGPoint(x: cx - w, y: cy - w))
        path.closeSubpath()
        return path
    }
}

struct AvatarView: View {
    var size: CGFloat = 56
    var avatarURL: String?

    var body: some View {
        Group {
            if let avatarURL, let url = URL(string: avatarURL) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .shadow(color: AppTheme.accent.opacity(0.35), radius: 10, x: 0, y: 4)
    }

    private var fallback: some View {
        ZStack {
            Circle()
                .fill(AppTheme.heroGradient)
            SparkMark()
                .fill(Color.white)
                .frame(width: size * 0.55, height: size * 0.55)
        }
    }
}

struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.05), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 2)
    }
}

extension View {
    func card() -> some View {
        modifier(CardModifier())
    }
}

struct QuotaBar: View {
    /// 剩余百分比 0...100
    var remainingPercent: Int

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(AppTheme.quotaColor(remainingPercent: remainingPercent))
                    .frame(width: geometry.size.width * CGFloat(max(0, min(100, remainingPercent))) / 100)
            }
        }
        .frame(height: 8)
        .animation(.easeInOut(duration: 0.4), value: remainingPercent)
    }
}

struct SectionTitle: View {
    var title: String
    var systemImage: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundColor(AppTheme.accent)
            Text(title)
                .font(.headline)
            Spacer()
        }
    }
}
