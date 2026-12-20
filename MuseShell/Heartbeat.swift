import Foundation

/// 会话心跳：周期性轻量请求 muse.ai，记录当前账号
/// 最后检查时间与在线状态，保活会话。参考多账号壳的
/// heartbeat 做法，不参与页面渲染。
@MainActor
final class HeartbeatService: ObservableObject {
    static let shared = HeartbeatService()

    @Published var lastCheck: Date?
    @Published var lastStatus: String = "未检查"
    @Published var checkCount: Int = 0

    private var timer: Timer?

    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "heartbeatEnabled") as? Bool ?? true
    }

    var intervalMinutes: Double {
        let value = UserDefaults.standard.double(forKey: "heartbeatIntervalMinutes")
        return value > 0 ? value : 5
    }

    func start() {
        stop()
        guard isEnabled else { return }
        Task { await beat() }
        timer = Timer.scheduledTimer(
            withTimeInterval: intervalMinutes * 60, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in await self?.beat() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func beat() async {
        var request = URLRequest(url: URL(string: "https://muse.ai/")!)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        request.setValue("MuseShell/1.8 (heartbeat)", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            lastStatus = code > 0 && code < 400 ? "在线 (HTTP \(code))" : "异常 (HTTP \(code))"
        } catch {
            lastStatus = "离线：\(error.localizedDescription)"
        }
        lastCheck = Date()
        checkCount += 1
        let profileID = UserDefaults.standard.string(forKey: "activeProfileID") ?? "main"
        UserDefaults.standard.set(lastCheck, forKey: "heartbeatLastCheck-\(profileID)")
        UserDefaults.standard.set(lastStatus, forKey: "heartbeatStatus-\(profileID)")
    }

    func status(for profileID: String) -> String? {
        guard let date = UserDefaults.standard.object(
            forKey: "heartbeatLastCheck-\(profileID)"
        ) as? Date,
        let status = UserDefaults.standard.string(
            forKey: "heartbeatStatus-\(profileID)"
        ) else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return "\(status) · \(formatter.string(from: date))"
    }
}
