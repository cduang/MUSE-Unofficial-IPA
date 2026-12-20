import SwiftUI
import UserNotifications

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
    @State private var selectedTab: Tab = .muse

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
                .padding(.top, selectedTab == .muse ? 46 : 0)
                .ignoresSafeArea(.container, edges: .bottom)

            // 原生页面盖在网页上，网页页时只显示工具栏。
            VStack(spacing: 0) {
                Group {
                    switch selectedTab {
                    case .chat:
                        Color(.systemBackground)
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

                if selectedTab != .muse {
                    tabBar
                }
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
                Task { await accounts.saveCurrentSession(webView: model.webView) }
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
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
            UIApplication.shared.applicationIconBadgeNumber = 0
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

    /// 网页页底栏：和竞品多账号壳一样的原生 Muse 按钮，
    /// 不是浏览器按钮。账号 / 下一个 / 保存会话 / 新会话 /
    /// 心跳 / 轮巡 / 设置。
    private var webBottomBar: some View {
        HStack(spacing: 0) {
            webBarButton("person.2", title: "账号") { selectedTab = .settings }
            webBarButton("arrow.right.circle", title: "下一个") {
                Task {
                    if await accounts.switchToNext(webView: model.webView) {
                        chatEngine.switchProfile(accounts.activeProfileID)
                        model.loadIdentity(for: accounts.activeProfileID)
                    }
                }
            }
            webBarButton("square.and.arrow.down", title: "保存会话") {
                Task { await accounts.saveCurrentSession(webView: model.webView) }
            }
            webBarButton("plus.bubble", title: "新会话") {
                model.createSideChat { _ in }
            }
            webBarButton("heart", title: "心跳") {
                Task { await HeartbeatService.shared.beat() }
            }
            webBarButton("arrow.triangle.2.circlepath", title: "轮巡") {
                Task {
                    if await accounts.switchToNext(webView: model.webView) {
                        chatEngine.switchProfile(accounts.activeProfileID)
                        model.loadIdentity(for: accounts.activeProfileID)
                    }
                }
            }
            webBarButton("gearshape", title: "设置") { selectedTab = .settings }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func webBarButton(_ icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.body)
                Text(title)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .foregroundColor(AppTheme.accent)
    }

    private var tabBar: some View {
        HStack {
            tabButton(.home, title: "首页", icon: "house.fill")
            tabButton(.muse, title: "Muse", icon: "sparkles")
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

    /// 网页页顶栏只留真正需要的：返回原生界面、当前身份、额度、刷新、更多。
    /// 轮巡/下一个/保存会话不占常驻位置：保存会话自动做，
    /// 切账号收进菜单。网页全高，官方底栏不被遮挡。
    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                selectedTab = .home
            } label: {
                Image(systemName: "house")
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            HStack(spacing: 8) {
                avatarView
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Text(model.museName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let status = model.identity.status {
                            Circle()
                                .fill(status == "空闲中" || status == "在线" ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(status)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    if let email = model.identity.email {
                        Text(email)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let remaining = quota.mainSnapshot?.planRemainingPercent {
                Text("额度 \(remaining)%")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AppTheme.accent.opacity(0.15), in: Capsule())
                    .foregroundColor(AppTheme.accent)
            }

            Button {
                model.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            Menu {
                Section("切换账号") {
                    ForEach(accounts.sortedProfiles) { profile in
                        Button {
                            switchToAccount(profile)
                        } label: {
                            if profile.id == accounts.activeProfileID {
                                Label(profile.name, systemImage: "checkmark")
                            } else {
                                Text(profile.name)
                            }
                        }
                    }
                }
                Button {
                    model.createSideChat { _ in }
                } label: {
                    Label("新建旁聊", systemImage: "plus.bubble")
                }
                Button {
                    selectedTab = .home
                } label: {
                    Label("首页与额度", systemImage: "house")
                }
                Button {
                    selectedTab = .settings
                } label: {
                    Label("账号与设置", systemImage: "gearshape")
                }
                Divider()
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
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var avatarView: some View {
        Group {
            if let urlString = model.identity.avatarURL,
               let url = URL(string: urlString) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Circle().fill(AppTheme.accent.opacity(0.2))
                }
            } else {
                Circle().fill(AppTheme.accent.opacity(0.2))
                    .overlay {
                        Image(systemName: "sparkles")
                            .font(.caption)
                            .foregroundColor(AppTheme.accent)
                    }
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(Circle())
    }

    private func switchToAccount(_ profile: AccountProfile) {
        Task {
            await accounts.switchTo(profile, webView: model.webView)
            chatEngine.switchProfile(accounts.activeProfileID)
            model.loadIdentity(for: accounts.activeProfileID)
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
