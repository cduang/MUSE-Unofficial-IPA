import Foundation
import WebKit

/// App 存储占用与清理：文档、缓存、临时文件、网页数据、
/// 下载的 .tipa 安装包。
@MainActor
final class StorageManager: ObservableObject {
    struct Entry: Identifiable {
        var id: String { name }
        var name: String
        var bytes: Int64
        var detail: String?
    }

    @Published var entries: [Entry] = []
    struct TipaFile: Identifiable {
        var id: String { url.path }
        var name: String
        var bytes: Int64
        var url: URL
    }

    @Published var tipaFiles: [TipaFile] = []
    @Published var isWorking = false
    @Published var message: String?

    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }

    func refresh() {
        isWorking = true
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            func size(of url: URL?) -> Int64 {
                guard let url, let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
                ) else { return 0 }
                var total: Int64 = 0
                for case let file as URL in enumerator {
                    let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    if values?.isRegularFile == true {
                        total += Int64(values?.fileSize ?? 0)
                    }
                }
                return total
            }

            let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            let tmp = fm.temporaryDirectory

            var tipas: [TipaFile] = []
            if let documents,
               let files = try? fm.contentsOfDirectory(
                   at: documents, includingPropertiesForKeys: [.fileSizeKey]
               ) {
                for file in files where ["tipa", "ipa"].contains(file.pathExtension.lowercased()) {
                    let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    tipas.append(TipaFile(name: file.lastPathComponent, bytes: bytes, url: file))
                }
            }

            let result: [Entry] = [
                Entry(name: "文档（聊天记录、下载的安装包）", bytes: size(of: documents), detail: documents?.path),
                Entry(name: "网页数据（登录状态、站点存储）", bytes: size(of: library?.appendingPathComponent("WebKit")), detail: nil),
                Entry(name: "缓存", bytes: size(of: caches), detail: caches?.path),
                Entry(name: "临时文件", bytes: size(of: tmp), detail: tmp.path),
            ]

            await MainActor.run {
                self.entries = result
                self.tipaFiles = tipas.sorted { $0.name > $1.name }
                self.isWorking = false
            }
        }
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 清理缓存：网页缓存（保留 Cookie 和登录状态）、
    /// URL 缓存、临时文件。不动聊天记录和账号。
    func clearCache() {
        isWorking = true
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeServiceWorkerRegistrations,
        ]
        WKWebsiteDataStore.default().removeData(
            ofTypes: cacheTypes,
            modifiedSince: .distantPast
        ) { [weak self] in
            URLCache.shared.removeAllCachedResponses()
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path) {
                for file in files {
                    try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(file))
                }
            }
            Task { @MainActor in
                self?.message = "缓存已清理，登录状态保留。网页下次打开会重新加载资源。"
                self?.refresh()
            }
        }
    }

    func deleteTipas() {
        for tipa in tipaFiles {
            try? FileManager.default.removeItem(at: tipa.url)
        }
        message = "已删除 \(tipaFiles.count) 个安装包。"
        refresh()
    }

    func deleteTipa(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        refresh()
    }
}
