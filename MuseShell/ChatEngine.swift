import Foundation
import UIKit
import UserNotifications
import WebKit

struct ChatMessage: Identifiable, Codable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    enum Status: String, Codable {
        case sending
        case streaming
        case done
        case failed
    }

    var id: UUID
    var role: Role
    var content: String
    var status: Status
    var error: String?
    var createdAt: Date
}

/// 原生聊天引擎：界面是原生 SwiftUI，发送和读回复通过
/// ChatScripts 的脚本驱动 muse.ai 页面（没有公开的聊天 API，
/// 所有非官方客户端都是这个原理）。网页标签页保留作兜底，
/// 审批、文件、作品等复杂交互在那里处理。
@MainActor
final class ChatEngine: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isWorking = false
    @Published private(set) var statusText: String?

    private var currentTask: Task<Void, Never>?
    private var historyURL: URL
    private var profileID: String
    private(set) var threadPath: String = "/"


    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        profileID = UserDefaults.standard.string(forKey: "activeProfileID") ?? "main"
        historyURL = support.appendingPathComponent("chat-history-\(profileID).json")
        loadHistory()
    }

    // MARK: - 发送

    func send(_ rawText: String, webView: WKWebView) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }

        let userMessage = ChatMessage(
            id: UUID(), role: .user, content: text,
            status: .done, error: nil, createdAt: Date()
        )
        let assistantMessage = ChatMessage(
            id: UUID(), role: .assistant, content: "",
            status: .sending, error: nil, createdAt: Date()
        )
        messages.append(userMessage)
        messages.append(assistantMessage)
        saveHistory()

        isWorking = true
        statusText = "正在发送…"
        let assistantID = assistantMessage.id
        currentTask = Task { [weak self] in
            guard let self else { return }
            await self.performTurn(text: text, assistantID: assistantID, webView: webView)
            self.isWorking = false
            self.statusText = nil
            self.currentTask = nil
        }
    }

    func cancelWaiting() {
        currentTask?.cancel()
        currentTask = nil
        isWorking = false
        statusText = nil
        if let index = messages.lastIndex(where: { $0.role == .assistant && $0.status != .done && $0.status != .failed }) {
            messages[index].status = .failed
            messages[index].error = "已停止等待。消息可能已经发出，去网页页看完整回复。"
            saveHistory()
        }
    }

    /// 切换账号后加载该账号自己的聊天记录。
    func switchProfile(_ profileID: String) {
        self.profileID = profileID
        threadPath = "/"
        historyURL = Self.historyURL(profileID: profileID, threadPath: "/")
        messages = []
        loadHistory()
    }

    /// 切换对话（主聊天/旁聊），本地记录按对话分文件。
    func switchThread(_ path: String) {
        guard !isWorking else { return }
        threadPath = path
        historyURL = Self.historyURL(profileID: profileID, threadPath: path)
        messages = []
        loadHistory()
    }

    private static func historyURL(profileID: String, threadPath: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        if threadPath == "/" {
            return support.appendingPathComponent("chat-history-\(profileID).json")
        }
        let sanitized = threadPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .replacingOccurrences(of: "/", with: "-")
        return support.appendingPathComponent("chat-history-\(profileID)-\(sanitized).json")
    }

    func clearHistory() {
        guard !isWorking else { return }
        messages = []
        saveHistory()
    }

    // MARK: - 一轮对话

    private func performTurn(text: String, assistantID: UUID, webView: WKWebView) async {
        guard await waitForPage(webView) else {
            fail(assistantID, "muse.ai 还没加载好。先去网页页确认已登录，再回来发。")
            return
        }
        await installHooksAndWake(webView)
        if await composerHasDraft(webView) {
            fail(assistantID, "网页输入框里有未发送的草稿，为避免覆盖没有发送。去网页页处理掉草稿再试。")
            return
        }

        let jobID = "job_" + String(UUID().uuidString.prefix(8))
        let sendJs = ChatScripts.buildSendJs(
            adapter: ChatScripts.museAdapter, jobId: jobID, promptText: text
        )

        var outcome = await attemptSend(webView, sendJs: sendJs, jobID: jobID, attempts: 10)
        if case .noComposer = outcome, !Task.isCancelled {
            // 当前页没有聊天框（可能停在 Feed/Library），先回首页再试。
            if webView.url?.path != "/" && webView.url?.path.isEmpty != true {
                statusText = "当前页没有聊天框，正在打开对话首页…"
                webView.load(URLRequest(url: WebViewModel.homeURL))
                _ = await waitForPage(webView)
                await installHooksAndWake(webView)
                if await composerHasDraft(webView) {
                    fail(assistantID, "网页输入框里有未发送的草稿，为避免覆盖没有发送。去网页页处理掉草稿再试。")
                    return
                }
                statusText = "正在发送…"
            }
            outcome = await attemptSend(webView, sendJs: sendJs, jobID: jobID, attempts: 24)
        }

        switch outcome {
        case .cancelled:
            return
        case .needsLogin(let message):
            fail(assistantID, "需要先登录：\(message) 去网页页登录后再发。")
            return
        case .failed(let message), .noComposer(let message):
            fail(assistantID, message)
            return
        case .sent:
            break
        }

        update(assistantID) { $0.status = .streaming }
        statusText = "Amani 正在回复…"
        await poll(assistantID: assistantID, webView: webView, jobID: jobID)
    }

    private enum SendOutcome {
        case sent
        case noComposer(String)
        case needsLogin(String)
        case failed(String)
        case cancelled
    }

    private func attemptSend(
        _ webView: WKWebView, sendJs: String, jobID: String, attempts: Int
    ) async -> SendOutcome {
        var lastNoComposer = "当前页面找不到聊天输入框。去网页页确认登录状态。"
        for attempt in 0..<attempts {
            if Task.isCancelled { return .cancelled }
            if let result = await evaluateJSON(webView, sendJs, as: SendResult.self) {
                if result.ok == true { return .sent }
                let status = result.status ?? "error"
                let message = Self.nonEmpty(result.error) ?? "发送失败。"
                switch status {
                case "no_composer", "retry_soon":
                    lastNoComposer = message
                case "needs_auth", "logged_out":
                    return .needsLogin(message)
                default:
                    return .failed(message)
                }
            } else if await pageHasJob(webView, jobID: jobID) {
                // 脚本结果丢了但页面里有任务记录，说明可能已发送，
                // 不能重试，否则会重复发。
                return .sent
            }
            if attempt < attempts - 1 {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        return .noComposer(lastNoComposer)
    }

    private func poll(assistantID: UUID, webView: WKWebView, jobID: String) async {
        let pollJs = ChatScripts.buildPollJs(
            adapter: ChatScripts.museAdapter, jobId: jobID, memberAlias: "Amani"
        )
        let deadline = Date().addingTimeInterval(600)
        var consecutiveSilentPolls = 0
        var lastRealText = ""

        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
            guard let result = await evaluateJSON(webView, pollJs, as: PollResult.self) else {
                consecutiveSilentPolls += 1
                if consecutiveSilentPolls >= 25 {
                    fail(assistantID, "页面停止响应了。消息已经发出，去网页页看完整回复。")
                    return
                }
                continue
            }
            consecutiveSilentPolls = 0
            let text = (result.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            switch result.state ?? "streaming" {
            case "streaming":
                if result.transient == true {
                    if lastRealText.isEmpty && !text.isEmpty {
                        statusText = text
                    }
                } else if !text.isEmpty && text != lastRealText {
                    lastRealText = text
                    statusText = "Amani 正在回复…"
                    update(assistantID, persist: false) { $0.content = text }
                }
            case "done":
                let reply = text.isEmpty ? lastRealText : text
                update(assistantID) {
                    if !reply.isEmpty { $0.content = reply }
                    $0.status = .done
                    $0.error = nil
                }
                QuotaService.shared.refreshMain(webView: webView)
                notifyReplyDone(reply)
                return
            case "stalled_retry":
                fail(assistantID, "消息看起来卡在发送中，没有自动重发以免重复。去网页页确认。")
                return
            case "needs_auth":
                fail(assistantID, "需要处理登录或审批：\(Self.nonEmpty(result.error) ?? "去网页页看一下。")")
                return
            default:
                fail(assistantID, Self.nonEmpty(result.error) ?? "回复出错。去网页页看完整情况。")
                return
            }
        }

        fail(assistantID, lastRealText.isEmpty
            ? "等了 10 分钟还没有回复。消息已经发出，去网页页看。"
            : "回复可能还没写完，去网页页看完整版。")
    }

    private func notifyReplyDone(_ reply: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        guard UserDefaults.standard.bool(forKey: "replyNotification") else { return }
        let content = UNMutableNotificationContent()
        content.title = "Amani 回复了"
        content.body = String(reply.prefix(120))
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 页面准备

    private func waitForPage(_ webView: WKWebView) async -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < 35 {
            if Task.isCancelled { return false }
            if let url = webView.url, url.host?.hasSuffix("muse.ai") == true {
                if !webView.isLoading { return true }
                if Date().timeIntervalSince(start) > 20 { return true }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return webView.url != nil
    }

    private func installHooksAndWake(_ webView: WKWebView) async {
        _ = try? await webView.evaluateJavaScript(ChatScripts.backgroundRafInitJs)
        _ = try? await webView.evaluateJavaScript(ChatScripts.netHookInitJs)
        let connecting = await evaluateJSON(webView, ChatScripts.wakeWebViewJs, as: WakeResult.self)?.connecting == true
        try? await Task.sleep(nanoseconds: 380_000_000)
        if connecting {
            for _ in 0..<7 {
                try? await Task.sleep(nanoseconds: 450_000_000)
                let still = await evaluateJSON(webView, ChatScripts.wakeWebViewJs, as: WakeResult.self)?.connecting == true
                if !still { break }
            }
        }
    }

    private func composerHasDraft(_ webView: WKWebView) async -> Bool {
        let adapterJSON = ChatScripts.jsonString(ChatScripts.museAdapter)
        let js = """
        (() => { try {
          const adapter = \(adapterJSON);
          const usable = (el) => {
            if (!el || el.disabled || el.readOnly) return false;
            const r = el.getBoundingClientRect();
            if (r.width < 80 || r.height < 16) return false;
            const ph = ((el.getAttribute('placeholder') || el.getAttribute('aria-label') || '') + '').toLowerCase();
            if (/\\b(search|filter)\\b|搜索|筛选/.test(ph)) return false;
            return true;
          };
          for (const sel of (adapter.composerSelectors || [])) {
            try {
              const matched = Array.from(document.querySelectorAll(sel)).filter(usable);
              if (matched.length > 0) {
                matched.sort((a, b) => b.getBoundingClientRect().bottom - a.getBoundingClientRect().bottom);
                const el = matched[0];
                return JSON.stringify({ draft: ((el.value || el.innerText || '') + '').trim().length > 0 });
              }
            } catch (_) {}
          }
          return JSON.stringify({ draft: false });
        } catch (_) { return JSON.stringify({ draft: false }); } })();
        """
        return await evaluateJSON(webView, js, as: DraftResult.self)?.draft == true
    }

    private func pageHasJob(_ webView: WKWebView, jobID: String) async -> Bool {
        let jobJSON = ChatScripts.jsonString(jobID)
        let js = "Boolean(window.__museGroupJobs && window.__museGroupJobs[\(jobJSON)])"
        return (try? await webView.evaluateJavaScript(js)) as? Bool ?? false
    }

    private func evaluateJSON<T: Decodable>(_ webView: WKWebView, _ js: String, as type: T.Type) async -> T? {
        guard let raw = (try? await webView.evaluateJavaScript(js)) as? String,
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - 状态与持久化

    private func update(_ id: UUID, persist: Bool = true, _ mutate: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        mutate(&messages[index])
        if persist { saveHistory() }
    }

    private func fail(_ id: UUID, _ message: String) {
        update(id) {
            $0.status = .failed
            $0.error = message
        }
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? JSONDecoder().decode([ChatMessage].self, from: data) else { return }
        messages = decoded.map { message in
            var message = message
            if message.status == .sending || message.status == .streaming {
                message.status = .failed
                message.error = "App 重启时这条还在等待回复，去网页页看完整回复。"
            }
            return message
        }
    }

    private func saveHistory() {
        let trimmed = Array(messages.suffix(200))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        try? data.write(to: historyURL, options: .atomic)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

private struct SendResult: Decodable {
    var ok: Bool?
    var status: String?
    var error: String?
}

private struct PollResult: Decodable {
    var state: String?
    var text: String?
    var transient: Bool?
    var error: String?
}

private struct WakeResult: Decodable {
    var connecting: Bool?
}

private struct DraftResult: Decodable {
    var draft: Bool?
}
