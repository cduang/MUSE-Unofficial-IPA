import SwiftUI
import UIKit
import WebKit
import UserNotifications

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
    @Published var identity: MuseIdentity = MuseIdentity()
    @Published var chatList: [ChatListItem] = []
    @Published var isRefreshingChats = false
    @Published var chatListStatus: String?
    /// 最近一次对话列表抓取的诊断信息（链接样本、接口路径），
    /// 抓不到时复制给开发者校准规则。
    @Published var chatListDiagnostics: String = ""

    @Published var hasPageContent: Bool = false
    var isWebTabVisible = false
    private var blankReloadAttempts = 0
    @Published var pageTextLength: Int = 0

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
        // 网页与 App 融合：视口锁定、去点击高亮、禁橡皮筋滚动，
        // 让 muse.ai 像原生界面一样贴合屏幕（参考 MuseLite）。
        let fusionScript = WKUserScript(
            source: """
            (function(){
              var m=document.querySelector('meta[name=viewport]');
              if(m){m.setAttribute('content','width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover');}
              var st=document.createElement('style');
              st.textContent='*{-webkit-tap-highlight-color:transparent}html,body{overscroll-behavior:none;-webkit-text-size-adjust:100%}::-webkit-scrollbar{display:none}';
              document.head.appendChild(st);
            })();
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        configuration.userContentController.addUserScript(fusionScript)
        configuration.suppressesIncrementalRendering = false
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: IdentityScript.source,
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
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        if UserDefaults.standard.bool(forKey: "desktopUA") {
            webView.customUserAgent = Self.desktopUserAgent
        }
        self.webView = webView

        let coordinator = Coordinator()
        self.coordinator = coordinator
        coordinator.model = self
        let refresh = UIRefreshControl()
        refresh.addTarget(coordinator, action: #selector(Coordinator.pullRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        webView.configuration.userContentController.add(coordinator, name: "museNotify")
        webView.configuration.userContentController.addUserScript(
            WKUserScript(source: Self.messageWatcherScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        coordinator.model = self
        let refresh = UIRefreshControl()
        refresh.addTarget(coordinator, action: #selector(Coordinator.pullRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        coordinator.observe(webView)

        let profileID = UserDefaults.standard.string(forKey: "activeProfileID") ?? "main"
        if let data = UserDefaults.standard.data(forKey: "museIdentity-\(profileID)"),
           let cached = try? JSONDecoder().decode(MuseIdentity.self, from: data) {
            identity = cached
        }
        webView.load(URLRequest(url: Self.homeURL))
        startAuthPolling()
    }

    private var authTimer: Timer?

    /// 登录是 SPA 内跳转，不触发 didFinish，所以要轮询登录状态，
    /// 否则网页里登录完了原生界面还显示未登录。
    private func startAuthPolling() {
        authTimer?.invalidate()
        // 轮询越频繁网页越卡：15 秒一次，身份齐了就不再扫，
        // 页面内容只在网页页可见时检查。
        authTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isLoggedIn != true { self.refreshAuthStatus() }
                if self.identity.name == nil || self.identity.avatarURL == nil || self.identity.email == nil {
                    self.refreshIdentity()
                }
                if self.isWebTabVisible { self.checkPageContent() }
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

    /// 监听页面新消息：MutationObserver 盯 DOM，新助手消息出现时通知原生层。
    static let messageWatcherScript = """
    (function(){
      if (window.__museNotifyInstalled) return;
      window.__museNotifyInstalled = true;
      var lastHash = '';
      function hash(t){var h=0;for(var i=0;i<t.length;i++){h=(h*31+t.charCodeAt(i))|0;}return ''+h;}
      function check(){
        try{
          var els=document.querySelectorAll('[data-message-role="assistant"], [class*="assistant"]');
          var text='';
          if(els.length){ text=(els[els.length-1].innerText||'').trim(); }
          if(!text) return;
          var h=hash(text.slice(0,500))+':'+text.length;
          if(lastHash && h!==lastHash && text.length>2){
            window.webkit.messageHandlers.museNotify.postMessage(text.slice(0,120));
          }
          lastHash=h;
        }catch(e){}
      }
      var timer=null;
      new MutationObserver(function(){ clearTimeout(timer); timer=setTimeout(check,1500); })
        .observe(document.documentElement,{childList:true,subtree:true});
      setTimeout(check,3000);
    })();
    """

    func notifyNewMessage(_ preview: String) {
        // 正在看网页时不打扰；切到其他页或后台才发本地通知。
        guard !isWebTabVisible || UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = museName
        content.body = preview
        content.sound = .default
        content.badge = 1
        let request = UNNotificationRequest(
            identifier: "muse-new-message-\(Date().timeIntervalSince1970)",
            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func loadHome() { open(path: "/") }

    func stopLoading() { webView.stopLoading() }

    /// 网页字号缩放，0.8 - 1.6。
    func adjustZoom(_ delta: CGFloat) {
        let next = min(1.6, max(0.8, webView.pageZoom + delta))
        webView.pageZoom = next
    }

    func copyCurrentURL() {
        if let url = webView.url {
            UIPasteboard.general.string = url.absoluteString
        }
    }

    /// 切换账号后加载该账号缓存的 Muse 身份，再从页面重新同步。
    func loadIdentity(for profileID: String) {
        if let data = UserDefaults.standard.data(forKey: "museIdentity-\(profileID)"),
           let cached = try? JSONDecoder().decode(MuseIdentity.self, from: data) {
            identity = cached
        } else {
            identity = MuseIdentity()
        }
        isLoggedIn = nil
        refreshIdentity()
        refreshAuthStatus()
    }

    func cachedIdentity(for profileID: String) -> MuseIdentity? {
        guard let data = UserDefaults.standard.data(forKey: "museIdentity-\(profileID)") else { return nil }
        return try? JSONDecoder().decode(MuseIdentity.self, from: data)
    }

    var museName: String {
        if let name = identity.name,
           ["空闲中", "在线", "忙碌", "离线", "工作中", "思考中"].contains(name) {
            return "Muse"
        }
        return identity.name?.trimmingCharacters(in: .whitespaces).isEmpty == false
            ? identity.name! : "Amani"
    }

    func refreshIdentity() {
        if UserDefaults.standard.bool(forKey: "autoApprove") {
            webView.evaluateJavaScript("""
            (function(){
              var words=['批准','允许','Approve','Allow','确认执行'];
              var btns=document.querySelectorAll('button');
              for(var b of btns){
                var t=(b.innerText||'').trim();
                if(words.indexOf(t)>=0){ b.click(); return t; }
              }
              return '';
            })()
            """)
        }
        // 邮箱单独多路扫描：存储、Cookie、页面文字。
        let emailJS = """
        (function(){
          var re=/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}/;
          var pools=[document.cookie||'', document.body?document.body.innerText.slice(0,30000):''];
          try{for(var s of [localStorage,sessionStorage]){for(var i=0;i<s.length;i++){var v=s.getItem(s.key(i))||'';if(v.length<200000)pools.push(v);}}}catch(e){}
          for(var p of pools){var m=p.match(re);if(m)return m[0];}
          return '';
        })()
        """
        webView.evaluateJavaScript(emailJS) { [weak self] result, _ in
            guard let self, let email = result as? String, !email.isEmpty else { return }
            DispatchQueue.main.async {
                if self.identity.email != email {
                    self.identity.email = email
                    let profileID = UserDefaults.standard.string(forKey: "activeProfileID") ?? "main"
                    if let encoded = try? JSONEncoder().encode(self.identity) {
                        UserDefaults.standard.set(encoded, forKey: "museIdentity-\(profileID)")
                    }
                }
            }
        }
        let statusJS = """
        (function(){
          var words=['空闲中','工作中','思考中','忙碌','在线','离线'];
          var text=document.body?document.body.innerText.slice(0,8000):'';
          for(var w of words){ if(text.indexOf(w)>=0) return w; }
          return '';
        })()
        """
        webView.evaluateJavaScript(statusJS) { [weak self] result, _ in
            guard let self, let status = result as? String, !status.isEmpty else { return }
            DispatchQueue.main.async {
                if self.identity.status != status {
                    self.identity.status = status
                }
            }
        }
        webView.evaluateJavaScript(IdentityScript.domScan) { [weak self] result, _ in
            guard let self,
                  let raw = result as? String,
                  let data = raw.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(MuseIdentity.self, from: data) else { return }
            DispatchQueue.main.async {
                var merged = self.identity
                if let name = decoded.name, !name.isEmpty, !["空闲中","在线","忙碌","离线","工作中","思考中"].contains(name) { merged.name = name }
                if let avatar = decoded.avatarURL, !avatar.isEmpty { merged.avatarURL = avatar }
                if let email = decoded.email, !email.isEmpty { merged.email = email }
                if merged != self.identity {
                    self.identity = merged
                    let profileID = UserDefaults.standard.string(forKey: "activeProfileID") ?? "main"
                    if let encoded = try? JSONEncoder().encode(merged) {
                        UserDefaults.standard.set(encoded, forKey: "museIdentity-\(profileID)")
                    }
                }
            }
        }
    }

    func refreshChatList() {
        guard !isRefreshingChats else { return }
        isRefreshingChats = true
        chatListStatus = "正在读取对话列表…"
        // 先尝试打开侧边栏（旁聊列表通常在里面），等它渲染再抓。
        webView.evaluateJavaScript(Self.openSidebarScript) { [weak self] _, _ in
            guard let self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                self.webView.evaluateJavaScript(Self.chatListScript) { [weak self] result, error in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.isRefreshingChats = false
                        guard let raw = result as? String,
                              let data = raw.data(using: .utf8),
                              let payload = try? JSONDecoder().decode(ChatListPayload.self, from: data) else {
                            self.chatListStatus = "读取失败：\(error?.localizedDescription ?? "页面未响应")"
                            return
                        }
                        self.chatListDiagnostics = payload.diagnostics
                        var seen = Set<String>(["/"])
                        var unique: [ChatListItem] = [ChatListItem(title: "主聊天", path: "/", isMain: true)]
                        for item in payload.items where !seen.contains(item.path) {
                            seen.insert(item.path)
                            unique.append(item)
                        }
                        self.chatList = unique
                        let sideCount = unique.count - 1
                        self.chatListStatus = sideCount > 0
                            ? "已读取 \(sideCount) 个旁聊"
                            : "没读到旁聊。先到网页页打开侧边栏确认旁聊在列表里，再回来刷新；还不行点下方复制诊断发我。"
                    }
                }
            }
        }
    }

    private struct ChatListPayload: Decodable {
        var items: [ChatListItem]
        var diagnostics: String
    }

    private static let openSidebarScript = """
    (() => {
      const selectors = [
        'button[aria-label*="侧边栏"]', 'button[aria-label*="对话列表"]',
        'button[aria-label*="菜单"]', 'button[aria-label*="Menu" i]',
        'button[aria-label*="sidebar" i]', '[data-testid*="sidebar" i] button',
        'button[aria-label*="历史"]', 'button[aria-label*="History" i]'
      ];
      for (const sel of selectors) {
        const el = document.querySelector(sel);
        if (el) { el.click(); return sel; }
      }
      return '';
    })()
    """

    private static let chatListScript = #"""
    (() => {
      const items = [];
      const seen = new Set();
      const samples = [];
      try {
        const anchors = Array.from(document.querySelectorAll('a[href]'));
        for (const a of anchors) {
          let url;
          try { url = new URL(a.href, location.origin); } catch (_) { continue; }
          if (url.origin !== location.origin) continue;
          const path = url.pathname;
          if (samples.length < 40 && path.length > 1) samples.push(path);
          const isChatPath = /^\/(chat|c|s|thread|side-chats?|conversation|conversations)\//.test(path)
            || /\/chat\/[A-Za-z0-9-]{8,}/.test(path);
          if (!isChatPath) continue;
          if (seen.has(path)) continue;
          seen.add(path);
          let title = (a.innerText || a.getAttribute('aria-label') || a.title || '').trim().split('\n')[0].trim();
          if (!title) title = '旁聊';
          items.push({ title: title.slice(0, 60), path: path, isMain: false });
          if (items.length >= 80) break;
        }
      } catch (_) {}
      const diagnostics = [
        'url: ' + location.href,
        'title: ' + document.title,
        'anchors: ' + document.querySelectorAll('a[href]').length,
        'samplePaths: ' + samples.slice(0, 25).join(' | '),
        'apiLog: ' + ((window.__museApiLog || []).slice(-25).join(' | ')),
        'identity: ' + JSON.stringify(window.__museIdentity || {})
      ].join('\n');
      return JSON.stringify({ items: items, diagnostics: diagnostics });
    })()
    """#

    /// 新建旁聊：点页面里的新建按钮，找不到就回首页让用户在网页里建。
    func createSideChat(completion: @escaping (Bool) -> Void) {
        let js = """
        (() => {
          const selectors = [
            'button[aria-label*="新对话"]', 'button[aria-label*="新建"]',
            'button[aria-label*="New chat" i]', 'a[aria-label*="New chat" i]',
            'button[title*="New chat" i]', '[data-testid*="new-chat" i]'
          ];
          for (const sel of selectors) {
            const el = document.querySelector(sel);
            if (el) { el.click(); return true; }
          }
          return false;
        })()
        """
        webView.evaluateJavaScript(js) { result, _ in
            DispatchQueue.main.async {
                completion((result as? Bool) == true)
            }
        }
    }

    /// 切到网页页时唤醒页面渲染，避免白屏快照。
    func wakePage() {
        webView.setNeedsLayout()
        webView.setNeedsDisplay()
        webView.scrollView.setNeedsDisplay()
        let js = """
        (() => {
          try {
            window.dispatchEvent(new Event('resize'));
            window.dispatchEvent(new Event('focus'));
            document.dispatchEvent(new Event('visibilitychange'));
          } catch (_) {}
        })()
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        checkPageContent()
    }

    func checkPageContent() {
        let js = "document.body ? (document.body.innerText || '').trim().length : 0"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let length = (result as? NSNumber)?.intValue ?? 0
                self.pageTextLength = length
                self.hasPageContent = length > 20
            }
        }
    }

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
            self.pageTextLength = textLength
            self.hasPageContent = textLength > 20
            if textLength > 20 { self.blankReloadAttempts = 0 }
            // 最多自动重载 2 次，避免空页面无限重载反而一直白屏。
            if textLength < 5, !self.webView.isLoading, self.blankReloadAttempts < 2,
               self.webView.url?.host?.hasSuffix("muse.ai") == true {
                self.blankReloadAttempts += 1
                self.webView.reloadFromOrigin()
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

final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    @objc func pullRefresh(_ sender: UIRefreshControl) {
        model?.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { sender.endRefreshing() }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "museNotify", let text = message.body as? String {
            DispatchQueue.main.async { [weak self] in
                self?.model?.notifyNewMessage(text)
            }
        }
    }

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

    /// 网页渲染进程被系统回收（内存压力时常见）后页面会白屏
    /// 且不再渲染，划掉后台重进才恢复就是这个原因。直接重载。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        model?.isLoading = true
        model?.hasPageContent = false
        webView.reload()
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


struct ChatListItem: Identifiable, Codable, Equatable {
    var id: String { path }
    var title: String
    var path: String
    var isMain: Bool
}
