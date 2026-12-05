import UIKit
import WebKit
import SafariServices

// Site-specific settings live in Info.plist so ChatGPT and Claude builds share this file:
//   AppHomeURL (String), AppInternalSuffixes ([String]), WKAppBoundDomains ([String], enables Service Workers)

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = WebViewController()
        w.makeKeyAndVisible()
        window = w
        return true
    }
}

enum Config {
    static let home = URL(string: Bundle.main.object(forInfoDictionaryKey: "AppHomeURL") as? String ?? "https://chatgpt.com/")!
    static let internalSuffixes = Bundle.main.object(forInfoDictionaryKey: "AppInternalSuffixes") as? [String] ?? []

    /// User toggle (3-finger long press menu). Default on.
    static var optimizations: Bool {
        get { UserDefaults.standard.object(forKey: "optimizations") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "optimizations") }
    }

    /// Third-party analytics / monitoring only. Feature-flag services (Statsig etc.) are left alone so the site keeps working.
    static let blockedHosts = [
        "datadoghq.com", "datadoghq-browser-agent.com", "browser-intake-datadoghq.com",
        "sentry.io", "sentry-cdn.com",
        "segment.io", "segment.com",
        "google-analytics.com", "googletagmanager.com", "doubleclick.net", "googleadservices.com",
        "amplitude.com", "mixpanel.com", "hotjar.com", "hotjar.io", "fullstory.com",
        "cloudflareinsights.com", "clarity.ms", "bat.bing.com", "connect.facebook.net",
        "intercomcdn.com", "intercom.io",
    ]

    /// WebKit content-blocker JSON (AdGuard-style host pattern).
    static var contentRules: String {
        let rules = blockedHosts.map { host -> String in
            let h = host.replacingOccurrences(of: ".", with: "\\\\.")
            return #"{"trigger":{"url-filter":"^https?://([^/:]+\\.)?\#(h)[/:]","load-type":["third-party"]},"action":{"type":"block"}}"#
        }
        return "[" + rules.joined(separator: ",") + "]"
    }

    /// Cheaper rendering: no backdrop blur (very expensive on older GPUs), no tap flash, no rubber-band, no callouts on links.
    static let speedCSS = """
    *,*::before,*::after{-webkit-backdrop-filter:none!important;backdrop-filter:none!important}
    *{-webkit-tap-highlight-color:transparent}
    a,img{-webkit-touch-callout:none}
    html,body{overscroll-behavior:none}
    """

    static var speedScript: String {
        """
        (function(){
          var css=\(jsString(speedCSS));
          function addStyle(){
            if(document.getElementById('__appspeed'))return;
            var s=document.createElement('style');s.id='__appspeed';s.textContent=css;
            (document.head||document.documentElement).appendChild(s);
          }
          function fixViewport(){
            if(!document.head)return;
            var m=document.querySelector('meta[name=viewport]');
            var c='width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no';
            if(m){ if(m.getAttribute('content').indexOf('user-scalable=no')<0) m.setAttribute('content',m.getAttribute('content')+',maximum-scale=1,user-scalable=no'); }
            else { m=document.createElement('meta');m.name='viewport';m.content=c;document.head.appendChild(m); }
          }
          addStyle();
          document.addEventListener('DOMContentLoaded',function(){addStyle();fixViewport();});
          new MutationObserver(function(){ if(document.head){addStyle();fixViewport();} })
            .observe(document.documentElement,{childList:true});
        })();
        """
    }

    private static func jsString(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        let arr = String(data: data, encoding: .utf8)!       // ["..."]
        return String(arr.dropFirst().dropLast())
    }
}

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private var webView: WKWebView!
    private let splash = UIView()
    private var splashRemoved = false

    override func loadView() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()                 // persistent cookies / login / HTTP cache
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []  // voice replies can autoplay
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.preferences.isFraudulentWebsiteWarningEnabled = false   // skip Safe Browsing lookups
        if Config.optimizations {
            cfg.userContentController.addUserScript(
                WKUserScript(source: Config.speedScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }

        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.customUserAgent = Self.safariUA()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        let sv = webView.scrollView
        sv.backgroundColor = .systemBackground
        sv.bounces = false
        sv.alwaysBounceVertical = false
        if #available(iOS 16.4, *) { webView.isInspectable = true }   // Mac Safari remote debugging
        view = webView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        installSplash()
        installMenuGesture()
        guard Config.optimizations else { webView.load(URLRequest(url: Config.home)); return }
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "speed-v1", encodedContentRuleList: Config.contentRules) { [weak self] list, error in
            guard let self else { return }
            if let list { self.webView.configuration.userContentController.add(list) }
            if let error { NSLog("rule list error: \(error)") }
            self.webView.load(URLRequest(url: Config.home))
        }
    }

    // MARK: Splash (hide white flash until first paint)
    private func installSplash() {
        splash.backgroundColor = .systemBackground
        splash.frame = view.bounds
        splash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        splash.addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: splash.centerYAnchor)])
        view.addSubview(splash)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.removeSplash() }
    }

    private func removeSplash() {
        guard !splashRemoved else { return }
        splashRemoved = true
        UIView.animate(withDuration: 0.15, animations: { self.splash.alpha = 0 }) { _ in self.splash.removeFromSuperview() }
    }

    // MARK: Menu: 3-finger long press
    private func installMenuGesture() {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(showMenu(_:)))
        g.numberOfTouchesRequired = 3
        g.minimumPressDuration = 0.8
        view.addGestureRecognizer(g)
    }

    @objc private func showMenu(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, presentedViewController == nil else { return }
        let a = UIAlertController(title: "菜单", message: "加速优化：\(Config.optimizations ? "开" : "关")", preferredStyle: .actionSheet)
        a.addAction(UIAlertAction(title: "刷新", style: .default) { _ in self.webView.reload() })
        a.addAction(UIAlertAction(title: "回到首页", style: .default) { _ in self.webView.load(URLRequest(url: Config.home)) })
        a.addAction(UIAlertAction(title: Config.optimizations ? "关闭加速优化（重开 App 生效）" : "开启加速优化（重开 App 生效）",
                                  style: .default) { _ in Config.optimizations.toggle() })
        a.addAction(UIAlertAction(title: "清除缓存（保留登录）", style: .destructive) { _ in
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                      WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeServiceWorkerRegistrations]
            WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { self.webView.reload() }
        })
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        a.popoverPresentationController?.sourceView = view
        a.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(a, animated: true)
    }

    // MARK: Helpers
    /// Mimic real Mobile Safari of the running iOS version.
    static func safariUA() -> String {
        let v = UIDevice.current.systemVersion                    // e.g. 16.6.1
        let short = v.split(separator: ".").prefix(2).joined(separator: ".")
        let osTok = v.replacingOccurrences(of: ".", with: "_")
        let model = UIDevice.current.userInterfaceIdiom == .pad ? "iPad; CPU OS" : "iPhone; CPU iPhone OS"
        return "Mozilla/5.0 (\(model) \(osTok) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(short) Mobile/15E148 Safari/604.1"
    }

    static func isInternal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return true }
        return Config.internalSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private func openExternally(_ url: URL) {
        if let s = url.scheme?.lowercased(), s == "http" || s == "https" {
            present(SFSafariViewController(url: url), animated: true)
        } else {
            UIApplication.shared.open(url)
        }
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        let scheme = url.scheme?.lowercased() ?? ""
        if !["http", "https", "about", "blob", "data"].contains(scheme) {
            UIApplication.shared.open(url); return decisionHandler(.cancel)   // mailto:, tel:, etc.
        }
        if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame ?? true,
           (scheme == "http" || scheme == "https"), !Self.isInternal(url) {
            openExternally(url); return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.removeSplash() }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { removeSplash() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { removeSplash() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { removeSplash() }

    /// iOS killed the page under memory pressure — reload silently.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: WKUIDelegate
    /// target=_blank / window.open
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if Self.isInternal(url) { webView.load(action.request) } else { openExternally(url) }
        }
        return nil
    }

    /// Microphone / camera for voice mode — grant without a second web prompt (system prompt still applies once).
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.grant)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }
}
