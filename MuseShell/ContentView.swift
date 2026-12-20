import SwiftUI

struct ContentView: View {
    @StateObject private var model = WebViewModel()
    @StateObject private var chatEngine = ChatEngine()
    @StateObject private var accounts = AccountStore()
    @StateObject private var updateChecker = UpdateChecker()
    @StateObject private var appLock = AppLockManager()
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var quota = QuotaService.shared
    @AppStorage("appearance") private var appearance = "system"
    @State private var selectedTab: Tab = .chat

    private enum Tab: Hashable {
        case chat
        case home
        case muse
        case settings
    }

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        ZStack {
            // 原生聊天发送时要驱动网页，网页不在前台时也保持挂载，
            // 这样页面几何尺寸真实、脚本能找到输入框。
            if selectedTab != .muse {
                MuseWebView(model: model)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }

            TabView(selection: $selectedTab) {
            ChatView(model: model, engine: chatEngine) {
                selectedTab = .muse
            }
            .tabItem {
                Label("对话", systemImage: "bubble.left.and.bubble.right.fill")
            }
            .tag(Tab.chat)

            NavigationStack {
                DashboardView(model: model, quota: quota) { path in
                    model.open(path: path)
                    selectedTab = .muse
                }
            }
            .tabItem {
                Label("首页", systemImage: "house.fill")
            }
            .tag(Tab.home)

            museTab
                .tabItem {
                    Label("网页", systemImage: "safari.fill")
                }
                .tag(Tab.muse)

            NavigationStack {
                SettingsView(
                    model: model, accounts: accounts,
                    updateChecker: updateChecker, appLock: appLock
) { profileID in
                    chatEngine.switchProfile(profileID)
                    model.loadIdentity(for: profileID)
                }
            }
            .tabItem {
                Label("设置", systemImage: "gearshape.fill")
            }
            .tag(Tab.settings)
            }
            .tint(AppTheme.accent)
            .preferredColorScheme(colorScheme)

            if !appLock.isUnlocked {
                LockScreenView(lock: appLock)
            }
        }
        .onChange(of: selectedTab) { tab in
            model.isWebTabVisible = tab == .muse
            if tab == .muse {
                // 网页在其他标签时被原生界面遮挡，渲染会被系统暂停，
                // 切回来先唤醒，1.5 秒后还白就自动恢复。
                model.wakePage()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    model.checkForBlankPage()
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                appLock.lockIfEnabled()
            } else if phase == .active {
                model.refreshAuthStatus()
                model.wakePage()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    model.checkForBlankPage()
                }
            }
        }
        .task {
            HeartbeatService.shared.start()
            if UserDefaults.standard.object(forKey: "autoCheckUpdate") as? Bool ?? true {
                await updateChecker.check()
            }
        }
        .alert(item: $updateChecker.availableUpdate) { update in
            Alert(
                title: Text("发现新版 \(update.tag)"),
                message: Text(update.notes.isEmpty ? "将跳转默认浏览器下载安装包，下载后点文件用巨魔打开安装，数据会保留。" : update.notes),
                primaryButton: .default(Text("浏览器下载安装")) {
                    updateChecker.install(update)
                },
                secondaryButton: .cancel(Text("稍后"))
            )
        }
    }

    // MARK: - Muse 标签页

    private var museTab: some View {
        VStack(spacing: 0) {
            toolbar
            ZStack {
                MuseWebView(model: model)

                if model.isLoading && model.progress < 1 {
                    VStack {
                        ProgressView(value: model.progress)
                            .progressViewStyle(.linear)
                            .tint(AppTheme.accent)
                        Spacer()
                    }
                }

                if !model.hasPageContent && model.errorMessage == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(model.isLoading ? "正在加载 muse.ai…" : "页面还没渲染出来，正在恢复…")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Button("重新加载") {
                            model.reload()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }

                if let message = model.errorMessage {
                    errorCard(message: message)
                }
            }
        }
        .background(Color(.systemBackground))
        .onAppear {
            model.wakePage()
            model.refreshIdentity()
            model.refreshChatList()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            toolbarButton(systemImage: "chevron.left", enabled: model.canGoBack) {
                model.goBack()
            }
            toolbarButton(systemImage: "chevron.right", enabled: model.canGoForward) {
                model.goForward()
            }

            VStack(spacing: 1) {
                Text(model.pageTitle.isEmpty ? "Muse" : model.pageTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(model.currentURL?.host ?? "muse.ai")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)

            toolbarButton(systemImage: "arrow.clockwise", enabled: true) {
                model.reload()
            }
            Menu {
                Button {
                    model.loadHome()
                } label: {
                    Label("回到对话首页", systemImage: "house")
                }
                Button {
                    model.shareCurrentPage()
                } label: {
                    Label("分享当前页", systemImage: "square.and.arrow.up")
                }
                Button {
                    model.openInSafari()
                } label: {
                    Label("在 Safari 打开", systemImage: "safari")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func toolbarButton(systemImage: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .foregroundColor(enabled ? AppTheme.accent : Color.secondary.opacity(0.4))
    }

    private func errorCard(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("页面加载失败")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("重新加载") {
                    model.reload()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)

                Button("回到首页") {
                    model.loadHome()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(32)
    }
}
