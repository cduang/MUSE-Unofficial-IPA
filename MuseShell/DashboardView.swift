import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: WebViewModel
    @ObservedObject var quota: QuotaService
    /// 打开 muse.ai 的某个路径并切到 Muse 标签页。
    var onOpen: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroCard
                quotaCard
                quickActions
                statusCard
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("首页")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            quota.refreshMain(webView: model.webView, force: true)
        }
        .onAppear {
            model.refreshAuthStatus()
            quota.refreshMain(webView: model.webView)
        }
    }

    // MARK: - Hero

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<9: return "早上好"
        case 9..<12: return "上午好"
        case 12..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                AvatarView(size: 58, avatarURL: model.identity.avatarURL)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(greeting)，我是 \(model.museName)")
                        .font(.title3.bold())
                        .foregroundColor(.white)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.isLoggedIn == true ? Color.green : Color.white.opacity(0.5))
                            .frame(width: 8, height: 8)
                        Text(model.isLoggedIn == true ? "已登录 muse.ai" : "打开 Muse 登录后即可使用")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                Spacer()
            }

            Button {
                onOpen("/")
            } label: {
                HStack {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                    Text("进入对话")
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundColor(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(AppTheme.heroGradient)
        )
        .shadow(color: AppTheme.accent.opacity(0.30), radius: 16, x: 0, y: 8)
    }

    // MARK: - 额度

    private var quotaCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionTitle(title: "额度", systemImage: "gauge.with.dots.needle.50percent")
                Button {
                    quota.refreshMain(webView: model.webView, force: true)
                } label: {
                    if quota.isRefreshingMain {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .foregroundColor(AppTheme.accent)
                    }
                }
                .disabled(quota.isRefreshingMain)
            }

            HStack(spacing: 12) {
                AvatarView(size: 44, avatarURL: model.identity.avatarURL)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.museName)
                        .font(.headline)
                    Text(model.identity.email ?? "邮箱同步中…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            Divider()

            if let snapshot = quota.mainSnapshot {
                quotaRow(
                    label: snapshot.planLabel,
                    value: snapshot.planValue,
                    subtext: snapshot.planSubtext,
                    remainingPercent: snapshot.planRemainingPercent
                )
                if let extraLabel = snapshot.extraLabel, let extraValue = snapshot.extraValue {
                    Divider()
                    quotaRow(
                        label: extraLabel,
                        value: extraValue,
                        subtext: snapshot.extraSubtext,
                        remainingPercent: snapshot.extraRemainingPercent
                    )
                }
                if let subtext = snapshot.planSubtext, !subtext.isEmpty {
                    LabeledContent("重置 / 到期", value: subtext)
                        .font(.subheadline)
                }
                if snapshot.extraLabel != nil {
                    LabeledContent("额外词元到期", value: snapshot.extraSubtext ?? "永不过期")
                        .font(.subheadline)
                }
                Text("更新于 \(snapshot.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("还没有额度数据。先进入 Muse 登录，再回来下拉刷新。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        }
        .card()
    }

    private func quotaRow(label: String, value: String, subtext: String?, remainingPercent: Int?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Text(value)
                    .font(.headline)
                if let remainingPercent {
                    Text("剩余 \(remainingPercent)%")
                        .font(.subheadline.bold())
                        .foregroundColor(AppTheme.quotaColor(remainingPercent: remainingPercent))
                }
            }
            if let remainingPercent {
                QuotaBar(remainingPercent: remainingPercent)
            }
            if let subtext, !subtext.isEmpty {
                Text(subtext)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 快捷入口

    private struct QuickAction: Identifiable {
        var id: String { path }
        var title: String
        var systemImage: String
        var path: String
        var color: Color
    }

    private let actions: [QuickAction] = [
        QuickAction(title: "对话", systemImage: "bubble.left.and.bubble.right.fill", path: "/", color: .indigo),
        QuickAction(title: "Feed", systemImage: "newspaper.fill", path: "/feed", color: .orange),
        QuickAction(title: "Ideas", systemImage: "lightbulb.fill", path: "/ideas", color: .yellow),
        QuickAction(title: "目标", systemImage: "checkmark.circle.fill", path: "/goals", color: .green),
        QuickAction(title: "资料库", systemImage: "folder.fill", path: "/library", color: .blue),
        QuickAction(title: "作品", systemImage: "square.grid.2x2.fill", path: "/artifacts", color: .purple),
    ]

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "快捷入口", systemImage: "bolt.fill")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(actions) { action in
                    Button {
                        onOpen(action.path)
                    } label: {
                        VStack(spacing: 9) {
                            Image(systemName: action.systemImage)
                                .font(.title3)
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .background(action.color.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            Text(action.title)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(.tertiarySystemGroupedBackground))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .card()
    }

    // MARK: - 状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "当前页面", systemImage: "safari.fill")
            LabeledContent("标题", value: model.pageTitle.isEmpty ? "—" : model.pageTitle)
            LabeledContent("地址", value: model.currentURL?.host ?? "muse.ai")
            LabeledContent("状态", value: model.isLoading ? "加载中…" : "已加载")
        }
        .font(.subheadline)
        .card()
    }
}
