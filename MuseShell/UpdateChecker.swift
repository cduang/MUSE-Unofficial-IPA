import Foundation
import UIKit

struct AppUpdate: Identifiable, Equatable {
    var id: String { tag }
    var tag: String
    var name: String
    var notes: String
    var downloadURL: URL
    var buildNumber: Int
}

/// 热更新：检查 GitHub Releases 里的 .tipa，
/// 有新版就通过 TrollStore 的 URL Scheme 跳转安装
/// （apple-magnifier://install?url=...，巨魔会自己下载）。
@MainActor
final class UpdateChecker: ObservableObject {
    @Published var availableUpdate: AppUpdate?
    @Published private(set) var isChecking = false
    @Published private(set) var lastCheckMessage: String?

    private let latestReleaseURL = URL(
        string: "https://api.github.com/repos/cduang/MUSE-Unofficial-IPA/releases/latest"
    )!

    var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    func check(manual: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            var request = URLRequest(url: latestReleaseURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            if http.statusCode == 404 {
                lastCheckMessage = "仓库还没有发布 Release，热更新暂不可用。"
                return
            }
            guard http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard let asset = release.assets.first(where: {
                $0.name.lowercased().hasSuffix(".tipa") || $0.name.lowercased().hasSuffix(".ipa")
            }), let url = URL(string: asset.browserDownloadURL) else {
                lastCheckMessage = "最新 Release 里没有 .tipa 安装包。"
                return
            }
            let build = Self.buildNumber(fromTag: release.tagName)
            if build > currentBuild {
                availableUpdate = AppUpdate(
                    tag: release.tagName,
                    name: release.name ?? release.tagName,
                    notes: release.body ?? "",
                    downloadURL: url,
                    buildNumber: build
                )
                lastCheckMessage = "发现新版 \(release.tagName)。"
            } else {
                availableUpdate = nil
                lastCheckMessage = manual ? "已经是最新版（\(currentVersion) build \(currentBuild)）。" : nil
            }
        } catch {
            lastCheckMessage = manual ? "检查更新失败：\(error.localizedDescription)" : nil
        }
    }

    /// 跳转巨魔商店安装。巨魔会自己下载 .tipa 并弹出安装确认。
    func install(_ update: AppUpdate) {
        let encoded = update.downloadURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let schemeURL = URL(string: "apple-magnifier://install?url=\(encoded)") else { return }
        UIApplication.shared.open(schemeURL)
    }

    /// tag 格式 v1.4-build5，取 build 后面的数字比较新旧。
    static func buildNumber(fromTag tag: String) -> Int {
        if let range = tag.range(of: "build"),
           let number = Int(tag[range.upperBound...].filter(\.isNumber)) {
            return number
        }
        return 0
    }
}

private struct GitHubRelease: Decodable {
    var tagName: String
    var name: String?
    var body: String?
    var assets: [Asset]

    struct Asset: Decodable {
        var name: String
        var browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case assets
    }
}
