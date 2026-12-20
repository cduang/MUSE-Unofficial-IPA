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

    /// 跳转巨魔商店安装。
    /// 注意：apple-magnifier 是系统放大器的 scheme，巨魔只是
    /// 借用它；如果巨魔没接管，就会打开放大器。所以先试
    /// trollstore://，不行再试 apple-magnifier，最后下载
    /// .tipa 到本地用分享菜单交给巨魔。
    func install(_ update: AppUpdate) {
        let encoded = update.downloadURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        // 和 TrollRecorder 一样走巨魔官方 scheme。注意必须先在
        // 巨魔商店设置里打开 URL Scheme，否则会打开系统放大器。
        let candidates = [
            "apple-magnifier://install?url=\(encoded)",
        ].compactMap(URL.init(string:))

        func tryOpen(_ index: Int) {
            guard index < candidates.count else {
                downloadAndShare(update)
                return
            }
            UIApplication.shared.open(candidates[index], options: [:]) { success in
                if !success {
                    Task { @MainActor in tryOpen(index + 1) }
                }
            }
        }
        tryOpen(0)
    }

    /// 兜底：把 .tipa 下载到本地，弹分享菜单选巨魔安装。
    func downloadAndShare(_ update: AppUpdate) {
        lastCheckMessage = "正在下载安装包…"
        Task {
            do {
                let (tempURL, _) = try await URLSession.shared.download(from: update.downloadURL)
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
                let destination = documents.appendingPathComponent(update.downloadURL.lastPathComponent)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                lastCheckMessage = "下载完成，在分享菜单里选巨魔安装。"
                Coordinator.present(
                    UIActivityViewController(activityItems: [destination], applicationActivities: nil)
                )
            } catch {
                lastCheckMessage = "下载失败：\(error.localizedDescription)"
            }
        }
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
