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

    /// No pinch / double-tap zoom: keep viewport locked even if the site rewrites its meta tag, and swallow gesture events.
    static let noZoomScript = """
    (function(){
      var want='width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no';
      function lock(){
        if(!document.head)return;
        var m=document.querySelector('meta[name=viewport]');
        if(!m){m=document.createElement('meta');m.name='viewport';document.head.appendChild(m);}
        var c=m.getAttribute('content')||'';
        if(c.indexOf('user-scalable=no')<0||c.indexOf('maximum-scale=1')<0){
          m.setAttribute('content',(c?c.replace(/,?\\s*(maximum-scale|minimum-scale|user-scalable)=[^,]*/g,'')+',':'')+'maximum-scale=1,user-scalable=no');
        }
      }
      ['gesturestart','gesturechange','gestureend'].forEach(function(t){
        document.addEventListener(t,function(e){e.preventDefault();},{passive:false});
      });
      document.addEventListener('touchmove',function(e){ if(e.touches&&e.touches.length>1) e.preventDefault(); },{passive:false});
      lock();
      document.addEventListener('DOMContentLoaded',lock);
      new MutationObserver(lock).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['content']});
    })();
    """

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
    private let diag = UITextView()
    private var diagLines: [String] = []
    private var finished = false
    private var crashCount = 0

    override func loadView() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()                 // persistent cookies / login / HTTP cache
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []  // voice replies can autoplay
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.preferences.isFraudulentWebsiteWarningEnabled = false   // skip Safe Browsing lookups
        cfg.userContentController.addUserScript(
            WKUserScript(source: Config.noZoomScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if Config.optimizations {
            cfg.userContentController.addUserScript(
                WKUserScript(source: Config.speedScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }

        // Container keeps the page below the status bar / above the home bar; its colour follows the page.
        let container = UIView()
        container.backgroundColor = .systemBackground
        webView = NoZoomWebView(frame: .zero, configuration: cfg)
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
        sv.contentInsetAdjustmentBehavior = .never
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        let g = container.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: g.topAnchor),
            webView.bottomAnchor.constraint(equalTo: g.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: g.trailingAnchor),
        ])
        view = container
        colorObs = webView.observe(\.themeColor, options: [.new]) { [weak self] _, _ in self?.syncBarColor() }
        colorObs2 = webView.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in self?.syncBarColor() }
    }

    private var colorObs: NSKeyValueObservation?
    private var colorObs2: NSKeyValueObservation?

    /// Paint status-bar / home-bar strips with the page's own colour so it still looks full-screen.
    private func syncBarColor() {
        let c = webView.themeColor ?? webView.underPageBackgroundColor ?? .systemBackground
        view.backgroundColor = c
        var white: CGFloat = 1, alpha: CGFloat = 1
        c.resolvedColor(with: traitCollection).getWhite(&white, alpha: &alpha)
        let style: UIStatusBarStyle = white < 0.5 ? .lightContent : .darkContent
        if style != barStyle { barStyle = style; setNeedsStatusBarAppearanceUpdate() }
    }
    private var barStyle: UIStatusBarStyle = .default
    override var preferredStatusBarStyle: UIStatusBarStyle { barStyle }

    override func viewDidLoad() {
        super.viewDidLoad()
        installSplash()
        installDiag()
        installMenuGesture()
        log("启动 iOS \(UIDevice.current.systemVersion) 优化=\(Config.optimizations ? "开" : "关")")
        guard Config.optimizations else { startLoad(); return }
        log("编译拦截规则…")
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "speed-v1", encodedContentRuleList: Config.contentRules) { [weak self] list, error in
            guard let self else { return }
            if let list { self.webView.configuration.userContentController.add(list); self.log("拦截规则 OK") }
            if let error { self.log("拦截规则失败: \(error.localizedDescription)") }
            self.startLoad()
        }
    }

    private func startLoad() {
        log("开始加载 \(Config.home.absoluteString)")
        webView.load(URLRequest(url: Config.home))
    }

    // MARK: Diagnostics (on screen until the page finishes loading)
    private func installDiag() {
        diag.isEditable = false
        diag.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        diag.textColor = .label
        diag.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.92)
        diag.layer.cornerRadius = 8
        diag.frame = CGRect(x: 12, y: view.bounds.height - 280, width: view.bounds.width - 24, height: 220)
        diag.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
        view.addSubview(diag)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, !self.finished else { return }
            self.log("20 秒仍未加载完。三指长按可开菜单（刷新/关闭优化）。请截图发给开发者。")
        }
    }

    private func log(_ s: String) {
        let t = String(format: "%.1f", ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1000))
        diagLines.append("[\(t)] \(s)")
        NSLog("diag: \(s)")
        DispatchQueue.main.async {
            self.diag.text = self.diagLines.suffix(40).joined(separator: "\n")
            self.view.bringSubviewToFront(self.diag)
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

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        log("连接中: \(webView.url?.host ?? "?")")
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        log("收到页面: \(webView.url?.host ?? "?")")
        disableZoom()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.removeSplash() }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        log("加载完成")
        disableZoom()
        removeSplash()
        if !finished {
            finished = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.diag.isHidden = true }
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("加载出错: \(Self.describe(error))"); removeSplash()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log("连接失败: \(Self.describe(error))"); removeSplash()
    }

    /// Native side of the zoom lock (WebKit may re-enable the pinch recognizer per page).
    private func disableZoom() {
        let sv = webView.scrollView
        sv.pinchGestureRecognizer?.isEnabled = false
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 1
        sv.setZoomScale(1, animated: false)
        webView.evaluateJavaScript("(document.querySelector('meta[name=viewport]')||{}).content") { [weak self] r, _ in
            self?.log("缩放: 上限 \(sv.maximumZoomScale) 双指 \(sv.pinchGestureRecognizer?.isEnabled == true ? "开" : "关") viewport=\(r ?? "无")")
        }
    }

    static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code) \(e.localizedDescription)"
    }

    /// Page process died (memory or crash). Reload, but give up after 3 so it can't loop forever.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        crashCount += 1
        log("网页进程崩溃（第 \(crashCount) 次）")
        diag.isHidden = false
        removeSplash()
        if crashCount <= 3 { webView.reload() } else { log("已停止自动重开。三指长按→关闭加速优化，重开 App 再试。") }
    }

    // MARK: WKUIDelegate
    /// target=_blank / window.open. Sign-in popups (Google etc.) must be real child windows so they can
    /// report back to the opener; plain external links still go to an in-app Safari sheet.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, let s = url.scheme?.lowercased(), s == "http" || s == "https",
           !Self.isInternal(url) {
            openExternally(url); return nil
        }
        log("弹出窗口: \(action.request.url?.host ?? "空白页")")
        let popup = PopupController(configuration: configuration)
        let top = presentedViewController ?? self
        top.present(popup, animated: true)
        return popup.webView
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

/// Child window for window.open (OAuth sign-in popups). Keeps the opener link so the login can report back.
final class PopupController: UIViewController, WKUIDelegate, WKNavigationDelegate {
    let webView: WKWebView

    init(configuration: WKWebViewConfiguration) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.customUserAgent = WebViewController.safariUA()
        webView.uiDelegate = self
        webView.navigationDelegate = self
        modalPresentationStyle = .pageSheet
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let bar = UINavigationBar()
        let item = UINavigationItem(title: "登录")
        item.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        bar.items = [item]
        bar.translatesAutoresizingMaskIntoConstraints = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar); view.addSubview(webView)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// window.close() from the sign-in page -> close the sheet.
    func webViewDidClose(_ webView: WKWebView) { dismiss(animated: true) }

    /// Nested popups: just open them in this same sheet.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request); return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, let s = url.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(s) {
            UIApplication.shared.open(url); return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }
}

/// WKWebView whose scroll view has nothing to zoom: WebKit re-enables pinch on every page/viewport change,
/// so answer the scroll-view delegate's "which view zooms?" with nil. Blocks pinch and double-tap zoom.
final class NoZoomWebView: WKWebView {
    @objc(viewForZoomingInScrollView:)
    func noZoomView(in scrollView: UIScrollView) -> UIView? { nil }
}