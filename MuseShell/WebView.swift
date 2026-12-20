import SwiftUI
import UIKit
import WebKit

/// 持有唯一的 WKWebView，在标签页之间切换时页面不重载、登录不掉。
/// 使用默认的持久化 websiteDataStore，Cookie 会保留。
/// iOS 16 没有按标识隔离的 data store，所以这个客户端是单账号的。
final class WebViewModel: ObservableObject {
    @Published var progress: Double = 0
    @Published var isLoading: Bool = true
    @Published var errorMessage: String?
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var currentURL: URL?
    @Published var pageTitle: String = ""
    @Published var isLoggedIn: Bool?

    let webView: WKWebView
    private let coordinator: Coordinator

    static let homeURL = URL(string: "https://muse.ai")!

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        // 在 UA 后面补上 Safari 标识，让网站按移动版 Safari 正常下发页面。
        configuration.applicationNameForUserAgent = "Version/16.4 Safari/604.1"
        configuration.suppressesIncrementalRendering = false
        // 页面在原生标签页后面挂载时，WKWebView 会把页面当作
        // 不可见，rAF 和定时器被节流，SPA 容易白屏/变慢。
        // 注入可见性伪装和 rAF 垫片，让页面一直按前台运行。
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.visibilityScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: ChatScripts.backgroundRafInitJs,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        // 额度读取脚本（来自 muse-switcher，MIT），在页面加载前注入。
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: QuotaService.userScriptSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = true
        webView.scrollView.keyboardDismissMode = .interactive
        webView.scrollView.decelerationRate = .normal
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        if UserDefaults.standard.bool(forKey: "desktopUA") {
            webView.customUserAgent = Self.desktopUserAgent
        }
        self.webView = webView

        let coordinator = Coordinator()
        self.coordinator = coordinator
        coordinator.model = self
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        coordinator.observe(webView)

        webView.load(URLRequest(url: Self.homeURL))
        startAuthPolling()
    }

    private static let visibilityScript = """
    (() => {
      try {
        Object.defineProperty(document, 'hidden', { get: () => false });
        Object.defineProperty(document, 'visibilityState', { get: () => 'visible' });
        document.hasFocus = () => true;
      } catch (_) {}
    })();
    """

    private var authTimer: Timer?

    /// 登录是 SPA 内跳转，不触发 didFinish，所以要轮询登录状态，
    /// 否则网页里登录完了原生界面还显示未登录。
    private func startAuthPolling() {
        authTimer?.invalidate()
        authTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAuthStatus()
            }
        }
    }

    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    // MARK: - 导航

    func open(path: String) {
        guard let url = URL(string: "https://muse.ai" + path) else { return }
        errorMessage = nil
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    func reload() {
        errorMessage = nil
        if webView.url == nil {
            open(path: "/")
        } else {
            webView.reload()
        }
    }

    func loadHome() { open(path: "/") }

    func shareCurrentPage() {
        guard let url = webView.url else { return }
        let shareSheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        Coordinator.present(shareSheet)
    }

    func openInSafari() {
        guard let url = webView.url else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - 设置

    func setDesktopUserAgent(_ enabled: Bool) {
        webView.customUserAgent = enabled ? Self.desktopUserAgent : nil
        webView.reload()
    }

    func clearCache() {
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            self?.webView.reload()
        }
    }

    func signOut() {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            guard let self else { return }
            self.isLoggedIn = false
            QuotaService.shared.clearMain()
            self.loadHome()
        }
    }

    func refreshAuthStatus() {
        let js = """
        (() => {
          try {
            if (typeof window.__museVerifySession === 'function') window.__museVerifySession(false);
          } catch (_) {}
          return window.__museAuthCheck ? window.__museAuthCheck.status : 'unknown';
        })()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result as? String {
                case "ok":
                    if self.isLoggedIn != true {
                        self.isLoggedIn = true
                        QuotaService.shared.refreshMain(webView: self.webView, force: true)
                    }
                case "invalid":
                    self.isLoggedIn = false
                default:
                    break
                }
            }
        }
    }

    /// 白屏看门狗：加载完成几秒后页面还是空的，自动重载一次。
    func checkForBlankPage() {
        let js = """
        (() => {
          try {
            const text = (document.body && document.body.innerText || '').trim();
            const children = document.body ? document.body.children.length : 0;
            return JSON.stringify({ textLength: text.length, children: children });
          } catch (_) { return JSON.stringify({ textLength: 0, children: 0 }); }
        })()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self,
                  let raw = result as? String,
                  let data = raw.data(using: .utf8),
                  let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let textLength = info["textLength"] as? Int else { return }
            if textLength < 5, !self.webView.isLoading,
               self.webView.url?.host?.hasSuffix("muse.ai") == true {
                self.webView.reload()
            }
        }
    }
}

struct MuseWebView: UIViewRepresentable {
    @ObservedObject var model: WebViewModel

    func makeUIView(context: Context) -> WKWebView {
        model.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    weak var model: WebViewModel?
    private var observations: [NSKeyValueObservation] = []

    func observe(_ webView: WKWebView) {
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                DispatchQueue.main.async { self?.model?.progress = webView.estimatedProgress }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                DispatchQueue.main.async { self?.model?.canGoBack = webView.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                DispatchQueue.main.async { self?.model?.canGoForward = webView.canGoForward }
            },
            webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                DispatchQueue.main.async { self?.model?.currentURL = webView.url }
            },
            webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                DispatchQueue.main.async { self?.model?.pageTitle = webView.title ?? "" }
            },
        ]
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        model?.isLoading = true
        model?.errorMessage = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model?.isLoading = false
        model?.progress = 1
        model?.refreshAuthStatus()
        if webView.url?.host?.hasSuffix("muse.ai") == true {
            QuotaService.shared.refreshMain(webView: webView)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.model?.checkForBlankPage()
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    private func handleFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        model?.isLoading = false
        model?.errorMessage = error.localizedDescription
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(scheme) {
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    // MARK: - WKUIDelegate

    /// 登录弹窗等 window.open 在当前 WebView 里打开，Cookie 留在同一会话。
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        Self.present(alert)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler(true) })
        Self.present(alert)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        Self.present(alert)
    }

    // MARK: - WKDownloadDelegate

    private var downloadDestination: URL?

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        var destination = documents.appendingPathComponent(suggestedFilename)
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            let name = (suggestedFilename as NSString).deletingPathExtension
            let ext = (suggestedFilename as NSString).pathExtension
            let candidate = ext.isEmpty ? "\(name)-\(counter)" : "\(name)-\(counter).\(ext)"
            destination = documents.appendingPathComponent(candidate)
            counter += 1
        }
        downloadDestination = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadDestination else { return }
        downloadDestination = nil
        Self.present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadDestination = nil
        model?.errorMessage = "下载失败：\(error.localizedDescription)"
    }

    // MARK: - 呈现

    static func present(_ viewController: UIViewController) {
        guard let presenter = topViewController() else { return }
        if let popover = viewController.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        presenter.present(viewController, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
