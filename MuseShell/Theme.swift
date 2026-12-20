import SwiftUI

enum AppTheme {
    static let accent = Color(red: 0.45, green: 0.32, blue: 0.95)
    static let accentPink = Color(red: 0.92, green: 0.30, blue: 0.62)
    static let accentGradient = LinearGradient(
        colors: [accent, accentPink],
        startPoint: .leading, endPoint: .trailing)
    static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.13, green: 0.10, blue: 0.32),
            Color(red: 0.38, green: 0.26, blue: 0.88),
            Color(red: 0.85, green: 0.32, blue: 0.62),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let cardRadius: CGFloat = 24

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
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .stroke(LinearGradient(colors: [Color.white.opacity(0.35), AppTheme.accent.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            )
            .shadow(color: AppTheme.accent.opacity(0.10), radius: 14, x: 0, y: 6)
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
                    .fill(remainingPercent < 30 ? AnyShapeStyle(AppTheme.quotaColor(remainingPercent: remainingPercent)) : AnyShapeStyle(AppTheme.accentGradient))
                    .frame(width: geometry.size.width * CGFloat(max(0, min(100, remainingPercent))) / 100)
            }
        }
        .frame(height: 9)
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

/// 原生页背景：柔和的紫粉光晕，和官方 Muse 的粉紫气质一致，
/// 深浅色都成立，不抢网页的戏。
struct PageBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            Circle()
                .fill(AppTheme.accent.opacity(scheme == .dark ? 0.28 : 0.16))
                .frame(width: 340, height: 340)
                .blur(radius: 90)
                .offset(x: -130, y: -260)
            Circle()
                .fill(AppTheme.accentPink.opacity(scheme == .dark ? 0.22 : 0.13))
                .frame(width: 300, height: 300)
                .blur(radius: 90)
                .offset(x: 150, y: 320)
        }
        .ignoresSafeArea()
    }
}
