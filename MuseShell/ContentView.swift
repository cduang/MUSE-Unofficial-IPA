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
    @AppStorage("desktopUA") private var desktopUA = false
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
            // 网页只挂载一次，永远在最底层，绝不换父视图。
            // 之前切标签时 WKWebView 在两个容器之间搬家，
            // 渲染层丢失后白屏，只能杀 App 恢复，这是根因。
            MuseWebView(model: model)
                .ignoresSafeArea(.container, edges: .bottom)

            // 原生页面盖在网页上，网页页时只显示工具栏。
            VStack(spacing: 0) {
                Group {
                    switch selectedTab {
                    case .chat:
                        ChatView(model: model, engine: chatEngine) {
                            selectedTab = .muse
                        }
                        .background(Color(.systemBackground))
                    case .home:
                        NavigationStack {
                            DashboardView(model: model, quota: quota) { path in
                                model.open(path: path)
                                selectedTab = .muse
                            }
                        }
                        .background(Color(.systemBackground))
                    case .muse:
                        museOverlay
                    case .settings:
                        NavigationStack {
                            SettingsView(
                                model: model, accounts: accounts,
                                updateChecker: updateChecker, appLock: appLock
                            ) { profileID in
                                chatEngine.switchProfile(profileID)
                                model.loadIdentity(for: profileID)
                            }
                        }
                        .background(Color(.systemBackground))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if selectedTab == .muse {
                    webBottomBar
                }
                tabBar
            }

            if !appLock.isUnlocked {
                LockScreenView(lock: appLock)
            }
        }
        .tint(AppTheme.accent)
        .preferredColorScheme(colorScheme)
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

    private var museOverlay: some View {
        VStack(spacing: 0) {
            toolbar
            ZStack {
                Color.clear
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
        .onAppear {
            model.wakePage()
            model.refreshIdentity()
        }
    }

    /// 网页页底栏：一排常用浏览器功能。
    private var webBottomBar: some View {
        HStack(spacing: 0) {
            webBarButton("chevron.left", enabled: model.canGoBack) { model.goBack() }
            webBarButton("chevron.right", enabled: model.canGoForward) { model.goForward() }
            webBarButton(model.isLoading ? "xmark" : "arrow.clockwise", enabled: true) {
                if model.isLoading { model.stopLoading() } else { model.reload() }
            }
            webBarButton("house", enabled: true) { model.loadHome() }
            webBarButton("plus.bubble", enabled: true) {
                model.createSideChat { _ in }
            }
            webBarButton("textformat.size.smaller", enabled: true) { model.adjustZoom(-0.1) }
            webBarButton("textformat.size.larger", enabled: true) { model.adjustZoom(0.1) }
            webBarButton("link", enabled: true) { model.copyCurrentURL() }
            webBarButton("square.and.arrow.up", enabled: true) { model.shareCurrentPage() }
            Menu {
                Button {
                    desktopUA.toggle()
                    model.setDesktopUserAgent(desktopUA)
                } label: {
                    Label(desktopUA ? "切回移动版网页" : "桌面版网页", systemImage: "desktopcomputer")
                }
                Button {
                    model.openInSafari()
                } label: {
                    Label("在 Safari 打开", systemImage: "safari")
                }
                Button {
                    model.clearCache()
                } label: {
                    Label("清除网页缓存", systemImage: "sparkles")
                }
                Button {
                    model.refreshChatList()
                } label: {
                    Label("刷新对话列表", systemImage: "list.bullet")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 4)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func webBarButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body)
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .foregroundColor(enabled ? AppTheme.accent : Color.secondary.opacity(0.4))
    }

    private var tabBar: some View {
        HStack {
            tabButton(.chat, title: "对话", icon: "bubble.left.and.bubble.right.fill")
            tabButton(.home, title: "首页", icon: "house.fill")
            tabButton(.muse, title: "网页", icon: "safari.fill")
            tabButton(.settings, title: "设置", icon: "gearshape.fill")
        }
        .padding(.top, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func tabButton(_ tab: Tab, title: String, icon: String) -> some View {
        Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.body)
                Text(title)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(selectedTab == tab ? AppTheme.accent : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
