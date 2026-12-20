import SwiftUI
import UserNotifications

struct SettingsView: View {
    @ObservedObject var model: WebViewModel
    @ObservedObject var accounts: AccountStore
    @ObservedObject var updateChecker: UpdateChecker
    @ObservedObject var appLock: AppLockManager
    var onProfileChanged: (String) -> Void
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("desktopUA") private var desktopUA = false
    @State private var showClearCacheConfirm = false
    @State private var showSignOutConfirm = false
    @State private var showAddAccount = false
    @State private var newAccountName = ""
    @State private var showWebHint = false
    @State private var renamingProfile: AccountProfile?
    @State private var renameText = ""
    @StateObject private var storage = StorageManager()

    @AppStorage("faceIDLock") private var faceIDLock = false
    @AppStorage("autoCheckUpdate") private var autoCheckUpdate = true
    @AppStorage("replyNotification") private var replyNotification = false
    @AppStorage("heartbeatEnabled") private var heartbeatEnabled = true
    @AppStorage("autoApprove") private var autoApprove = false
    @State private var backupStatus = ""
    @ObservedObject private var heartbeat = HeartbeatService.shared

    private var diagnosticsText: String {
        [
            "版本: \(versionText)",
            "系统: iOS \(UIDevice.current.systemVersion)",
            "账号: \(accounts.activeProfile.name)",
            "登录状态: \(model.isLoggedIn.map { $0 ? "已登录" : "未登录" } ?? "未知")",
            "当前页: \(model.currentURL?.absoluteString ?? "-")",
            "额度更新: \(QuotaService.shared.mainSnapshot?.checkedAt.description ?? "无")",
        ].joined(separator: "\n")
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    @ViewBuilder
    private var cookieBackupSection: some View {
            Section("Cookie 与备份") {
                Button("导出 Cookie 到剪贴板") {
                    Task {
                        let cookies = await accounts.allCookies()
                        let items = cookies.map { ["name": $0.name, "value": $0.value, "domain": $0.domain, "path": $0.path] }
                        if let data = try? JSONSerialization.data(withJSONObject: items),
                           let text = String(data: data, encoding: .utf8) {
                            UIPasteboard.general.string = text
                            backupStatus = "已导出 \(items.count) 个 Cookie"
                        }
                    }
                }
                Button("从剪贴板导入 Cookie") {
                    Task {
                        guard let text = UIPasteboard.general.string,
                              let data = text.data(using: .utf8),
                              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
                            backupStatus = "剪贴板里没有有效的 Cookie JSON"
                            return
                        }
                        var count = 0
                        for item in items {
                            if let name = item["name"], let value = item["value"],
                               let cookie = HTTPCookie(properties: [
                                   .name: name, .value: value,
                                   .domain: item["domain"] ?? ".muse.ai",
                                   .path: item["path"] ?? "/",
                               ]) {
                                await accounts.setCookie(cookie)
                                count += 1
                            }
                        }
                        backupStatus = "已导入 \(count) 个 Cookie，刷新网页生效"
                        model.reload()
                    }
                }
                Button("导出账号备份文件") {
                    Task {
                        let cookies = await accounts.allCookies()
                        let backup: [String: Any] = [
                            "version": 1,
                            "exportedAt": ISO8601DateFormatter().string(from: Date()),
                            "profiles": accounts.sortedProfiles.map { ["id": $0.id, "name": $0.name] },
                            "cookies": cookies.map { ["name": $0.name, "value": $0.value, "domain": $0.domain, "path": $0.path] },
                        ]
                        if let data = try? JSONSerialization.data(withJSONObject: backup, options: [.prettyPrinted]) {
                            let url = FileManager.default.temporaryDirectory
                                .appendingPathComponent("muse-backup.json")
                            try? data.write(to: url)
                            let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                            UIApplication.shared.connectedScenes
                                .compactMap { $0 as? UIWindowScene }
                                .first?.windows.first?.rootViewController?
                                .present(vc, animated: true)
                            backupStatus = "备份约 \(data.count / 1024) KB，分享时选存到文件可放 iCloud Drive"
                        }
                    }
                }
                Toggle("自动审批工具调用", isOn: $autoApprove)
                if !backupStatus.isEmpty {
                    Text(backupStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

    }

    var body: some View {
        Form {
            Section {
                ForEach(accounts.sortedProfiles) { profile in
                    AccountRowView(
                        profile: profile,
                        identity: profile.id == accounts.activeProfileID
                            ? model.identity
                            : (model.cachedIdentity(for: profile.id) ?? MuseIdentity()),
                        isActive: profile.id == accounts.activeProfileID,
                        heartbeatStatus: heartbeat.status(for: profile.id),
                        isSwitching: accounts.isSwitching,
                        onTap: {
                            Task {
                                await accounts.switchTo(profile, webView: model.webView)
                                onProfileChanged(accounts.activeProfileID)
                            }
                        },
                        onRename: {
                            renameText = profile.name
                            renamingProfile = profile
                        },
                        onSetMain: { accounts.setMain(profile) },
                        onDelete: { accounts.deleteProfile(profile) }
                    )
                }
                Button {
                    newAccountName = ""
                    showAddAccount = true
                } label: {
                    Label("添加账号", systemImage: "plus.circle.fill")
                }
                .disabled(accounts.isSwitching)
            } header: {
                Text("账号")
            } footer: {
                Text("每个账号的登录 Cookie 和聊天记录单独保存，切换时自动存档恢复，不用重新登录。同一时间只有一个账号在线，切换后页面会重新加载。添加账号后去网页页登录新账号。")
            }

            Section("外观") {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("桌面版网页", isOn: $desktopUA)
                    .onChange(of: desktopUA) { enabled in
                        model.setDesktopUserAgent(enabled)
                    }
            } header: {
                Text("网页")
            } footer: {
                Text("开启后以桌面浏览器身份加载 muse.ai，界面信息更全，但字会更小。切换后页面会自动刷新。")
            }

            cookieBackupSection

            Section("数据") {
                Button("清除网页缓存") {
                    showClearCacheConfirm = true
                }
                Button("退出登录", role: .destructive) {
                    showSignOutConfirm = true
                }
            }

            Section {
                Toggle("\(appLock.biometryName)解锁", isOn: Binding(
                    get: { faceIDLock },
                    set: { enabled in
                        Task {
                            let ok = await appLock.setEnabled(enabled)
                            faceIDLock = ok ? enabled : false
                        }
                    }
                ))
                Toggle("回复完成通知", isOn: $replyNotification)
                    .onChange(of: replyNotification) { enabled in
                        if enabled {
                            UNUserNotificationCenter.current()
                                .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                        }
                    }
            } header: {
                Text("安全与通知")
            } footer: {
                Text("开启解锁后，启动和从后台回来都要验证。通知只在回复完成时发本地通知，没有远程推送。")
            }

            Section {
                Toggle("启动时自动检查更新", isOn: $autoCheckUpdate)
                Toggle("会话心跳保活", isOn: $heartbeatEnabled)
                    .onChange(of: heartbeatEnabled) { _ in
                        HeartbeatService.shared.start()
                    }
                if heartbeatEnabled, let last = heartbeat.lastCheck {
                    Text("心跳：\(heartbeat.lastStatus)，最后检查 \(last.formatted(date: .omitted, time: .shortened))，共 \(heartbeat.checkCount) 次")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Button {
                    Task { await updateChecker.check(manual: true) }
                } label: {
                    HStack {
                        Text("检查更新")
                        Spacer()
                        if updateChecker.isChecking {
                            ProgressView()
                        }
                    }
                }
                .disabled(updateChecker.isChecking)
                if let update = updateChecker.availableUpdate {
                    Button {
                        updateChecker.install(update)
                    } label: {
                        Label("安装新版 \(update.tag)（浏览器下载）", systemImage: "arrow.down.circle.fill")
                    }
                }
                if let message = updateChecker.lastCheckMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("热更新")
            } footer: {
                Text("从 GitHub Releases 检查 .tipa 新版，跳转巨魔商店下载安装，账号和数据保留。")
            }

            Section("存储空间") {
                ForEach(storage.entries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                            if let detail = entry.detail {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Text(StorageManager.format(entry.bytes))
                            .foregroundColor(.secondary)
                    }
                }
                HStack {
                    Text("总计").font(.body.weight(.semibold))
                    Spacer()
                    Text(StorageManager.format(storage.totalBytes))
                        .font(.body.weight(.semibold))
                }
                if !storage.tipaFiles.isEmpty {
                    ForEach(storage.tipaFiles) { tipa in
                        HStack {
                            Label(tipa.name, systemImage: "shippingbox")
                                .lineLimit(1)
                            Spacer()
                            Text(StorageManager.format(tipa.bytes))
                                .foregroundColor(.secondary)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                storage.deleteTipa(tipa.url)
                            }
                        }
                    }
                    Button(role: .destructive) {
                        storage.deleteTipas()
                    } label: {
                        Label("删除全部下载的安装包", systemImage: "trash")
                    }
                }
                Button {
                    storage.clearCache()
                } label: {
                    HStack {
                        Label("清理缓存（保留登录状态）", systemImage: "sparkles")
                        Spacer()
                        if storage.isWorking { ProgressView() }
                    }
                }
                .disabled(storage.isWorking)
                Button {
                    storage.refresh()
                } label: {
                    Label("重新统计", systemImage: "arrow.clockwise")
                }
                if let message = storage.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            Section("关于") {
                LabeledContent("版本", value: versionText)
                LabeledContent("最低系统", value: "iOS 16.0")
                Link(destination: URL(string: "https://github.com/cduang/MUSE-Unofficial-IPA")!) {
                    HStack {
                        Text("GitHub 仓库")
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(.secondary)
                    }
                }
                Button("复制诊断信息") {
                    UIPasteboard.general.string = diagnosticsText
                }
                Text("非官方自用客户端，原生聊天加 muse.ai 网页。没有远程推送和桌面小组件。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("设置")
        .onAppear { storage.refresh() }
        .alert("添加账号", isPresented: $showAddAccount) {
            TextField("账号名称", text: $newAccountName)
            Button("取消", role: .cancel) {}
            Button("添加并去登录") {
                Task {
                    if await accounts.addProfile(name: newAccountName, webView: model.webView) != nil {
                        onProfileChanged(accounts.activeProfileID)
                        showWebHint = true
                    }
                }
            }
        } message: {
            Text("当前账号会自动保存。添加后去网页页登录新账号。")
        }
        .alert("修改备注", isPresented: Binding(
            get: { renamingProfile != nil },
            set: { if !$0 { renamingProfile = nil } }
        )) {
            TextField("备注名", text: $renameText)
            Button("取消", role: .cancel) { renamingProfile = nil }
            Button("保存") {
                if let profile = renamingProfile {
                    accounts.renameProfile(profile, name: renameText)
                }
                renamingProfile = nil
            }
        }
        .alert("已切换到新账号", isPresented: $showWebHint) {
            Button("好", role: .cancel) {}
        } message: {
            Text("去网页页登录新账号，登录后对话和额度就是这个账号的。")
        }
        .confirmationDialog("清除网页缓存？", isPresented: $showClearCacheConfirm, titleVisibility: .visible) {
            Button("清除缓存", role: .destructive) {
                model.clearCache()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清缓存，不会退出登录。")
        }
        .confirmationDialog("退出登录？", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                model.signOut()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清除全部网页数据，下次需要重新登录。")
        }
    }
}


/// 账号行单独拆出来，避免设置页 body 过大导致编译器
/// type-check 超时。
private struct AccountRowView: View {
    var profile: AccountProfile
    var identity: MuseIdentity
    var isActive: Bool
    var heartbeatStatus: String?
    var isSwitching: Bool
    var onTap: () -> Void
    var onRename: () -> Void
    var onSetMain: () -> Void
    var onDelete: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                AvatarView(size: 44, avatarURL: identity.avatarURL)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.body.weight(.semibold))
                            .foregroundColor(.primary)
                        if profile.isMain {
                            Text("主账号")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.accent.opacity(0.15), in: Capsule())
                                .foregroundColor(AppTheme.accent)
                        }
                    }
                    Text("\(identity.name ?? "Muse")\(identity.email.map { " · \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    if let heartbeatStatus {
                        Text(heartbeatStatus)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(AppTheme.accent)
                }
            }
        }
        .disabled(isSwitching)
        .contextMenu {
            Button(action: onRename) {
                Label("修改备注", systemImage: "pencil")
            }
            if !profile.isMain {
                Button(action: onSetMain) {
                    Label("设为主账号并置顶", systemImage: "pin.fill")
                }
            }
            if !isActive {
                Button(role: .destructive, action: onDelete) {
                    Label("删除账号", systemImage: "trash")
                }
            }
        }
        .swipeActions {
            if !isActive {
                Button("删除", role: .destructive, action: onDelete)
            }
            Button("备注", action: onRename)
                .tint(.orange)
            if !profile.isMain {
                Button("置顶", action: onSetMain)
                    .tint(AppTheme.accent)
            }
        }
    }
}
