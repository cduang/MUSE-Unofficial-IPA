import Foundation
import WebKit

struct AccountProfile: Identifiable, Codable, Equatable {
    var id: String
    /// 备注名，用户可改。
    var name: String
    var createdAt: Date
    /// 主账号置顶显示。
    var isMain: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, createdAt, isMain
    }

    init(id: String, name: String, createdAt: Date, isMain: Bool = false) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.isMain = isMain
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        isMain = try container.decodeIfPresent(Bool.self, forKey: .isMain) ?? false
    }
}

/// 多账号隔离（iOS 16 版做法）。
///
/// iOS 16 没有 iOS 17 的 `WKWebsiteDataStore(forIdentifier:)`，
/// 没法给每个账号一个独立数据仓。替代方案和桌面版
/// muse-switcher 一样：每个账号的 Cookie 单独存档，切换时
/// 先把当前账号 Cookie 存好，再清空网页数据、恢复目标账号
/// 的 Cookie 并重新加载。同一时间只有一个账号在线，
/// 切换后需要页面重新加载，但不用重新登录。
/// 本地聊天记录也按账号分文件保存。
@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var profiles: [AccountProfile] = []
    @Published private(set) var activeProfileID: String
    @Published private(set) var isSwitching = false

    private let directory: URL
    private var profilesURL: URL { directory.appendingPathComponent("profiles.json") }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        directory = support.appendingPathComponent("accounts", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let savedActive = UserDefaults.standard.string(forKey: "activeProfileID") ?? "main"
        activeProfileID = savedActive

        if let data = try? Data(contentsOf: profilesURL),
           let decoded = try? JSONDecoder().decode([AccountProfile].self, from: data),
           !decoded.isEmpty {
            profiles = decoded
        } else {
            profiles = [AccountProfile(id: "main", name: "主账号", createdAt: Date(), isMain: true)]
            saveProfiles()
        }
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles[0].id
            UserDefaults.standard.set(activeProfileID, forKey: "activeProfileID")
        }
    }

    /// 主账号置顶，其余按创建时间。
    var sortedProfiles: [AccountProfile] {
        profiles.sorted {
            if $0.isMain != $1.isMain { return $0.isMain }
            return $0.createdAt < $1.createdAt
        }
    }

    func setMain(_ profile: AccountProfile) {
        for index in profiles.indices {
            profiles[index].isMain = profiles[index].id == profile.id
        }
        saveProfiles()
    }

    var activeProfile: AccountProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles[0]
    }

    // MARK: - 切换 / 新增 / 删除

    /// 切换到目标账号。返回后调用方负责刷新聊天记录。
    func switchTo(_ profile: AccountProfile, webView: WKWebView) async {
        guard profile.id != activeProfileID, !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }

        await saveCookies(for: activeProfileID, webView: webView)
        await clearWebsiteData()
        await restoreCookies(for: profile.id, webView: webView)

        activeProfileID = profile.id
        UserDefaults.standard.set(profile.id, forKey: "activeProfileID")
        QuotaService.shared.clearMain()
        webView.load(URLRequest(url: WebViewModel.homeURL))
    }

    /// 新增账号：保存当前账号，清空数据，进入登录页。
    /// 保存当前账号会话（Cookie 存档），和竞品「保存会话」一样。
    func saveCurrentSession(webView: WKWebView) async {
        await saveCookies(for: activeProfileID, webView: webView)
    }

    /// 切到下一个账号（竞品底栏「下一个」）。
    func switchToNext(webView: WKWebView) async -> Bool {
        let sorted = sortedProfiles
        guard sorted.count > 1,
              let index = sorted.firstIndex(where: { $0.id == activeProfileID }) else {
            return false
        }
        let next = sorted[(index + 1) % sorted.count]
        await switchTo(next, webView: webView)
        return true
    }

    func addProfile(name: String, webView: WKWebView) async -> AccountProfile? {
        guard !isSwitching else { return nil }
        isSwitching = true
        defer { isSwitching = false }

        await saveCookies(for: activeProfileID, webView: webView)
        await clearWebsiteData()

        let profile = AccountProfile(
            id: UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "账号 \(profiles.count + 1)" : name,
            createdAt: Date()
        )
        profiles.append(profile)
        saveProfiles()
        activeProfileID = profile.id
        UserDefaults.standard.set(profile.id, forKey: "activeProfileID")
        QuotaService.shared.clearMain()
        webView.load(URLRequest(url: WebViewModel.homeURL))
        return profile
    }

    func deleteProfile(_ profile: AccountProfile) {
        guard profile.id != activeProfileID, profiles.count > 1 else { return }
        profiles.removeAll { $0.id == profile.id }
        saveProfiles()
        try? FileManager.default.removeItem(at: cookieURL(for: profile.id))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.removeItem(
            at: support.appendingPathComponent("chat-history-\(profile.id).json")
        )
    }

    func renameProfile(_ profile: AccountProfile, name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        profiles[index].name = name
        saveProfiles()
    }

    // MARK: - Cookie 存档

    private func cookieURL(for profileID: String) -> URL {
        directory.appendingPathComponent("\(profileID).cookies.json")
    }

    private func saveCookies(for profileID: String, webView: WKWebView) async {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let stored: [[String: String]] = cookies.compactMap { cookie in
            guard let properties = cookie.properties else { return nil }
            var dict: [String: String] = [:]
            for (key, value) in properties {
                if let date = value as? Date {
                    dict[key.rawValue] = String(date.timeIntervalSince1970)
                } else {
                    dict[key.rawValue] = String(describing: value)
                }
            }
            return dict
        }
        if let data = try? JSONEncoder().encode(stored) {
            try? data.write(to: cookieURL(for: profileID), options: .atomic)
        }
    }

    private func restoreCookies(for profileID: String, webView: WKWebView) async {
        guard let data = try? Data(contentsOf: cookieURL(for: profileID)),
              let stored = try? JSONDecoder().decode([[String: String]].self, from: data) else {
            return
        }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for dict in stored {
            var properties: [HTTPCookiePropertyKey: Any] = [:]
            for (key, value) in dict {
                let propertyKey = HTTPCookiePropertyKey(key)
                if propertyKey == .expires, let timestamp = Double(value) {
                    let date = Date(timeIntervalSince1970: timestamp)
                    if date < Date() { continue }
                    properties[propertyKey] = date
                } else {
                    properties[propertyKey] = value
                }
            }
            if let cookie = HTTPCookie(properties: properties) {
                await store.setCookie(cookie)
            }
        }
    }

    private func clearWebsiteData() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                continuation.resume()
            }
        }
    }

    func allCookies() async -> [HTTPCookie] {
        await WKWebsiteDataStore.default().httpCookieStore.allCookies()
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
    }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            try? data.write(to: profilesURL, options: .atomic)
        }
    }
}

private extension WKHTTPCookieStore {
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            setCookie(cookie) {
                continuation.resume()
            }
        }
    }
}
