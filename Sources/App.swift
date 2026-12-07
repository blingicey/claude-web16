import UIKit
import WebKit
import SafariServices

// Site-specific settings live in Info.plist so ChatGPT and Claude builds share this file:
//   AppHomeURL (String), AppInternalSuffixes ([String])
// Do not add WKAppBoundDomains: with that key and no limitsNavigationsToAppBoundDomains, WebKit refuses every
// user script, evaluateJavaScript call and message handler (and setting the limit would break Google/Apple sign-in).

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
    ]

    /// WebKit content-blocker JSON (AdGuard-style host pattern).
    static var contentRules: String {
        let rules = blockedHosts.map { host -> String in
            let h = host.replacingOccurrences(of: ".", with: "\\\\.")
            return #"{"trigger":{"url-filter":"^https?://([^/:]+\\.)?\#(h)[/:]","load-type":["third-party"]},"action":{"type":"block"}}"#
        }
        return "[" + rules.joined(separator: ",") + "]"
    }

    /// Rule-list identifier carrying a stable checksum of the rules: the compiled list is reused from disk on later
    /// launches and rebuilt only when blockedHosts changes. (Not hashValue: that differs on every launch.)
    static let rulesID: String = {
        var h: UInt64 = 5381
        for b in Config.contentRules.utf8 { h = (h &* 33) &+ UInt64(b) }
        return "speed-" + String(h, radix: 36)
    }()

    /// Cheaper rendering and native feel: no backdrop blur (very expensive on older GPUs), no tap flash, no rubber-band,
    /// no callout on links (images keep theirs so long-press "Save to Photos" works), controls are not text-selectable
    /// (text fields and editors stay selectable whatever they sit in).
    static let speedCSS = """
    *,*::before,*::after{-webkit-backdrop-filter:none!important;backdrop-filter:none!important}
    *{-webkit-tap-highlight-color:transparent}
    a{-webkit-touch-callout:none}
    img{-webkit-touch-callout:default}
    button,[role=button],[role=tab],[role=menuitem],summary{-webkit-user-select:none;user-select:none}
    input,textarea,[contenteditable],[contenteditable] *{-webkit-user-select:text;user-select:text}
    html{touch-action:manipulation}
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
    /// (No touchmove listener: a non-passive one on document makes WebKit wait for the page before every scroll starts.)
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
      lock();
      document.addEventListener('DOMContentLoaded',lock);
      new MutationObserver(lock).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['content']});
    })();
    """

    /// Tells the app when the page has really painted, so the splash leaves at the right moment. It runs in WebKit's
    /// separate client world, so pages never see window.webkit and the app still looks like plain Safari to them.
    static let paintScript = """
    (function(){
      var sent=false;
      function tell(){ if(sent)return; sent=true; try{ window.webkit.messageHandlers.appPaint.postMessage(1); }catch(e){} }
      try{
        new PerformanceObserver(function(list){
          if(list.getEntriesByName('first-contentful-paint').length) tell();
        }).observe({type:'paint',buffered:true});
      }catch(e){}
      window.addEventListener('load',function(){ setTimeout(tell,0); });
    })();
    """

    private static func jsString(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        let arr = String(data: data, encoding: .utf8)!       // ["..."]
        return String(arr.dropFirst().dropLast())
    }
}

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler,
                               WKDownloadDelegate {
    private var webView: WKWebView!
    private let splash = UIView()
    private var splashRemoved = false
    private let diag = UITextView()
    private var diagLines: [String] = []
    private var finished = false
    private var crashCount = 0
    private var lastCrash = Date.distantPast
    private var reloadWhenActive = false
    private var started = false
    private var downloads: [ObjectIdentifier: URL] = [:]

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
        cfg.userContentController.add(self, contentWorld: .defaultClient, name: "appPaint")
        cfg.userContentController.addUserScript(
            WKUserScript(source: Config.paintScript, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                         in: .defaultClient))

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
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        guard Config.optimizations else { startLoad(); return }
        // WebKit keeps the compiled list on disk: look it up first, compile only on first run or after the list changed.
        WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: Config.rulesID) { [weak self] cached, _ in
            guard let self else { return }
            if let cached {
                self.webView.configuration.userContentController.add(cached)
                self.log("拦截规则 OK（缓存）")
                self.startLoad()
            } else {
                self.compileRules()
            }
        }
    }

    private func compileRules() {
        log("编译拦截规则…")
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: Config.rulesID, encodedContentRuleList: Config.contentRules) { [weak self] list, error in
            guard let self else { return }
            if let list { self.webView.configuration.userContentController.add(list); self.log("拦截规则 OK") }
            if let error { self.log("拦截规则失败: \(error.localizedDescription)") }
            self.startLoad()
        }
    }

    private func startLoad() {
        started = true
        log("开始加载 \(Config.home.absoluteString)")
        webView.load(URLRequest(url: Config.home))
    }

    /// Reload the current page, or start over when nothing was ever loaded (reload() does nothing then).
    private func reloadPage() {
        // After the web process is killed, url is nil but the history still holds the page the user was on:
        // reload() brings that page back. Only go home when nothing was ever loaded.
        if webView.url == nil, webView.backForwardList.currentItem == nil { startLoad() } else { webView.reload() }
    }

    @objc private func appBecameActive() {
        if reloadWhenActive {
            reloadWhenActive = false
            log("回到前台，重新载入")
            reloadPage()
        } else if started, !finished, webView.url == nil, !webView.isLoading {
            log("回到前台，上次没连上，重试")      // the very first load failed (e.g. no network at launch)
            startLoad()
        }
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
        a.addAction(UIAlertAction(title: "刷新", style: .default) { _ in self.reloadPage() })
        a.addAction(UIAlertAction(title: "回到首页", style: .default) { _ in self.webView.load(URLRequest(url: Config.home)) })
        a.addAction(UIAlertAction(title: Config.optimizations ? "关闭加速优化（重开 App 生效）" : "开启加速优化（重开 App 生效）",
                                  style: .default) { _ in Config.optimizations.toggle() })
        a.addAction(UIAlertAction(title: "清除缓存（保留登录）", style: .destructive) { _ in
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                      WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeServiceWorkerRegistrations]
            WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { self.reloadPage() }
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
        if action.shouldPerformDownload {      // <a download> / blob: save, instead of navigating the chat page away
            log("下载请求: \(scheme) \(url.host ?? "")")
            return decisionHandler(.download)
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
        // Normally the page's first-paint message removes the splash; this is the fallback if it never arrives.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.removeSplash() }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        log("加载完成")
        disableZoom()
        removeSplash()
        finished = true
        // After every load, not just the first: the log is shown again whenever the page process dies.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            // The page process died again while this was waiting: its log (maybe "stopped reloading") must stay up.
            guard let self, Date().timeIntervalSince(self.lastCrash) > 1.5 else { return }
            self.diag.isHidden = true
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("加载出错: \(Self.describe(error))"); removeSplash()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log("连接失败: \(Self.describe(error))"); removeSplash()
    }

    // MARK: Downloads (<a download>, blob:, attachment responses) -> temp file -> share sheet
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let showable = navigationResponse.canShowMIMEType
        // Frames: exactly what WebKit does when there is no delegate method.
        guard navigationResponse.isForMainFrame else { return decisionHandler(showable ? .allow : .cancel) }
        let http = navigationResponse.response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let attachment = (http?.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased().hasPrefix("attachment")
        if attachment || !showable, (200...299).contains(status), status != 204, status != 205 {
            log("转为下载: \(navigationResponse.response.mimeType ?? "?")")
            return decisionHandler(.download)
        }
        decisionHandler(showable ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = suggestedFilename.replacingOccurrences(of: "/", with: "_")
        let file = dir.appendingPathComponent(name.isEmpty ? "download" : name)
        downloads[ObjectIdentifier(download)] = file
        log("下载: \(file.lastPathComponent)")
        completionHandler(file)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let folder = file.deletingLastPathComponent()
        guard let top = presenter() else {
            log("下载完成，但现在弹不出分享面板: \(file.lastPathComponent)")
            _ = try? FileManager.default.removeItem(at: folder)
            return
        }
        log("下载完成: \(file.lastPathComponent)")
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.completionWithItemsHandler = { _, _, _, _ in _ = try? FileManager.default.removeItem(at: folder) }
        share.popoverPresentationController?.sourceView = top.view
        share.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY,
                                                                 width: 1, height: 1)
        top.present(share, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            _ = try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        log("下载失败: \(Self.describe(error))")
    }

    // MARK: WKScriptMessageHandler
    /// First contentful paint reported by Config.paintScript. Popups share the content controller, so check the sender.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "appPaint", message.webView === webView else { return }
        log("首帧已绘制")
        removeSplash()
    }

    /// Native side of the zoom lock (WebKit may re-enable the pinch recognizer per page).
    private func disableZoom() {
        let sv = webView.scrollView
        sv.pinchGestureRecognizer?.isEnabled = false
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 1
        sv.setZoomScale(1, animated: false)
        webView.evaluateJavaScript("(document.querySelector('meta[name=viewport]')||{}).content") { [weak self] r, e in
            let err = e.map { " JS失败: " + WebViewController.describe($0) } ?? ""
            self?.log("缩放: 上限 \(sv.maximumZoomScale) 双指 \(sv.pinchGestureRecognizer?.isEnabled == true ? "开" : "关") viewport=\(r ?? "无")\(err)")
        }
    }

    static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code) \(e.localizedDescription)"
    }

    /// Page process died (memory or crash). Reload; only more than 3 deaths within a minute of each other count as
    /// a crash loop, so ordinary background memory kills never use the limit up.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if Date().timeIntervalSince(lastCrash) > 60 { crashCount = 0 }
        lastCrash = Date()
        crashCount += 1
        log("网页进程崩溃（第 \(crashCount) 次）")
        guard UIApplication.shared.applicationState == .active else {
            reloadWhenActive = true      // killed while in the background: reload quietly when the user comes back
            log("App 不在前台，回来时再重新载入")
            return
        }
        diag.isHidden = false
        removeSplash()
        if crashCount <= 3 { reloadPage() } else { log("已停止自动重开。三指长按→关闭加速优化，重开 App 再试。") }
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

    /// Top-most controller that can present right now; nil while off-screen, mid-transition or when an alert is up.
    /// The JS panel handlers below must always be called (WebKit raises an exception otherwise), so when nothing
    /// can be shown they answer with the default instead of presenting.
    private func presenter() -> UIViewController? {
        guard viewIfLoaded?.window != nil else { return nil }
        var top: UIViewController = self
        while let p = top.presentedViewController {
            if p.isBeingDismissed || p.isBeingPresented || p is UIAlertController { return nil }
            top = p
        }
        return top
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let top = presenter() else { log("alert 无法显示，已跳过"); return completionHandler() }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        top.present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let top = presenter() else { log("confirm 无法显示，按取消处理"); return completionHandler(false) }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        top.present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard let top = presenter() else { log("prompt 无法显示，按取消处理"); return completionHandler(nil) }
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak a] _ in
            completionHandler(a?.textFields?.first?.text ?? "")
        })
        top.present(a, animated: true)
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
    func webViewDidClose(_ webView: WKWebView) {
        if let tc = transitionCoordinator {
            // Still animating in (already-signed-in popups close at once): UIKit drops a dismiss now, so wait for the end.
            tc.animate(alongsideTransition: nil) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in self?.dismiss(animated: true) }
            }
        } else {
            dismiss(animated: true)
        }
    }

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
        // The handler must always be called (WebKit raises an exception otherwise): skip the alert if it cannot show.
        guard viewIfLoaded?.window != nil, presentedViewController == nil, !isBeingPresented, !isBeingDismissed else {
            return completionHandler()
        }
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