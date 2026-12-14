import AppKit
import RefbinCore
import WebKit

/// A plugin's web canvas. The WKWebView is created when the window opens and torn down
/// as soon as it closes, so a closed canvas holds no WebContent process or memory.
///
/// The page sees `window.refbin.post(message)` and `window.refbin.onmessage`. It can only
/// load files from the plugin folder; remote loads are blocked unless the plugin has the
/// network permission. Storage is non-persistent.
@MainActor
final class PluginCanvasWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private let request: PluginCanvasRequest
    private let onMessage: (JSONValue) -> Void
    private let onClose: () -> Void
    private var webView: WKWebView?
    private var isLoaded = false
    private var queued: [JSONValue] = []
    private var didClose = false

    static let bridgeScript = """
    (() => {
      const handler = window.webkit.messageHandlers.refbin;
      const bridge = {
        onmessage: null,
        post(message) { handler.postMessage(JSON.parse(JSON.stringify(message === undefined ? null : message))); },
        __receive(message) { if (typeof bridge.onmessage === 'function') bridge.onmessage(message); },
      };
      Object.defineProperty(window, 'refbin', { value: bridge, enumerable: true });
    })();
    """

    init(request: PluginCanvasRequest, onMessage: @escaping (JSONValue) -> Void, onClose: @escaping () -> Void) {
        self.request = request
        self.onMessage = onMessage
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: request.width, height: request.height),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = request.title
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 240)
        window.center()
        window.setFrameAutosaveName("PluginCanvas-\(request.pluginID)")
        super.init(window: window)
        window.delegate = self
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func load() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(WeakMessageHandler(self), name: "refbin")
        configuration.userContentController = controller
        let webView = WKWebView(frame: window?.contentView?.bounds ?? .zero, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        window?.contentView?.addSubview(webView)
        self.webView = webView

        let start = { [weak self] in
            guard let self, let webView = self.webView else { return }
            webView.loadFileURL(request.entryURL, allowingReadAccessTo: request.readAccessURL)
        }
        guard !request.allowsNetwork else { return start() }
        let rules = #"[{"trigger":{"url-filter":"^(https?|wss?|ftp)://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "refbin-plugin-offline", encodedContentRuleList: rules) { [weak self] list, _ in
            MainActor.assumeIsolated {
                if let list { self?.webView?.configuration.userContentController.add(list) }
                start()
            }
        }
    }

    func post(_ message: JSONValue) {
        guard isLoaded, let webView else {
            queued.append(message)
            return
        }
        webView.evaluateJavaScript("window.refbin.__receive(\(message.jsonString));")
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        let pending = queued
        queued = []
        pending.forEach(post)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Stay inside the plugin folder; links to the web open in the browser instead.
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        if url.isFileURL, url.standardizedFileURL.path.hasPrefix(request.readAccessURL.path) {
            decisionHandler(.allow)
        } else if url.scheme == "about" {
            decisionHandler(.allow)
        } else {
            if navigationAction.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        close()
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage(JSONValue(any: message.body))
    }

    // MARK: - Teardown

    func windowWillClose(_ notification: Notification) {
        tearDown()
    }

    override func close() {
        super.close()
        tearDown()
    }

    private func tearDown() {
        guard !didClose else { return }
        didClose = true
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
            webView.configuration.userContentController.removeAllUserScripts()
            webView.removeFromSuperview()
        }
        webView = nil
        queued = []
        onClose()
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
