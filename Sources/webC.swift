// webC: a full-screen web app shell. Requires iOS 26 or later.
import SwiftUI
import WebKit

@main
struct WebCApp: App {
    init() { UIApplication.shared.applicationSupportsShakeToEdit = false }
    var body: some Scene { WindowGroup { RootView() } }
}

// MARK: - Shake
extension Notification.Name { static let shake = Notification.Name("shake") }

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .shake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

// MARK: - Screens
struct RootView: View {
    @AppStorage("sites") private var saved = ""
    @State private var current: Browser?
    @State private var cache: [String: Browser] = [:]   // keeps each site where you left it
    @State private var input = ""

    private var sites: [String] { saved.split(separator: "\n").map(String.init) }

    var body: some View {
        ZStack {
            if let current {
                WebContainer(webView: current.webView)
                    .id(ObjectIdentifier(current))
                    .ignoresSafeArea(.container)
                    .transition(.opacity)
            } else {
                home
            }
        }
        .statusBarHidden(current != nil)
        .persistentSystemOverlays(current != nil ? .hidden : .automatic)
        .defersSystemGestures(on: current != nil ? .vertical : [])
        .onReceive(NotificationCenter.default.publisher(for: .shake)) { _ in
            guard current != nil else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            current?.webView.endEditing(true)
            withAnimation { current = nil }
        }
    }

    private var home: some View {
        List {
            ForEach(sites, id: \.self) { site in
                Button { open(site) } label: {
                    Label(URL(string: site)?.host() ?? site, systemImage: "globe")
                }
            }
            .onDelete { offsets in
                var list = sites
                offsets.forEach { cache[list[$0]] = nil }
                list.remove(atOffsets: offsets)
                saved = list.joined(separator: "\n")
            }
        }
        .scrollContentBackground(sites.isEmpty ? .hidden : .automatic)
        .safeAreaInset(edge: sites.isEmpty ? .top : .bottom) {
            HStack {
                TextField("Enter a website", text: $input)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(add)
                    .padding(.horizontal, 20)
                    .frame(height: 52)
                    .glassEffect(.regular.interactive(), in: .capsule)
                Button(action: add) {
                    Image(systemName: "arrow.right").frame(width: 28, height: 36)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(input.isEmpty)
                .accessibilityLabel("Open website")
            }
            .padding()
            .padding(.top, sites.isEmpty ? 240 : 0)
        }
    }

    private func add() {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.host() != nil else { return }
        let site = url.absoluteString
        if !sites.contains(site) { saved = (sites + [site]).joined(separator: "\n") }
        input = ""
        open(site)
    }

    private func open(_ site: String) {
        guard let url = URL(string: site) else { return }
        let browser = cache[site] ?? Browser(url: url)
        cache[site] = browser
        withAnimation { current = browser }
    }
}

struct WebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

// MARK: - Web view without the bar above the keyboard
final class BarlessWebView: WKWebView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let content = scrollView.subviews.first(where: {
            String(describing: type(of: $0)).hasPrefix("WKContent")
        }) else { return }
        let name = "BarlessContentView"
        if let cls = NSClassFromString(name) { object_setClass(content, cls); return }
        guard let base = object_getClass(content),
              let sub = objc_allocateClassPair(base, name, 0) else { return }
        let block: @convention(block) (AnyObject) -> UIView? = { _ in nil }
        class_addMethod(sub, #selector(getter: UIResponder.inputAccessoryView),
                        imp_implementationWithBlock(block), "@@:")
        objc_registerClassPair(sub)
        object_setClass(content, sub)
    }
}

// MARK: - Chrome-like defaults. :where() lets each site's own CSS win.
let injected = """
const s = document.createElement('style');
s.textContent = `
:where(html){-webkit-tap-highlight-color:rgba(0,0,0,.1);-webkit-text-size-adjust:100%}
:where(a,button,img){-webkit-touch-callout:none}
:where(button,input[type=button],input[type=submit],input[type=reset]){
 -webkit-appearance:none;background:#efefef;color:#000;border:1px solid #767676;border-radius:4px;padding:2px 6px}
:where(input:not([type]),input[type=text],input[type=email],input[type=password],input[type=search],input[type=number],input[type=tel],input[type=url],textarea,select){
 -webkit-appearance:none;background:#fff;color:#000;border:1px solid #767676;border-radius:4px;padding:2px 4px}
:where(select){padding-right:20px;background:#fff url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' fill='none' stroke='black' stroke-width='1.5'/%3E%3C/svg%3E") no-repeat right 6px center}
:where(input[type=checkbox],input[type=radio]){
 -webkit-appearance:none;width:13px;height:13px;border:1px solid #767676;border-radius:2px;background:#fff;vertical-align:middle}
:where(input[type=radio]){border-radius:50%}
:where(input[type=checkbox]:checked){background:#0075ff;border-color:#0075ff;box-shadow:inset 0 0 0 2px #fff}
:where(input[type=radio]:checked){border:4px solid #0075ff}
`;
document.documentElement.prepend(s);
addEventListener('DOMContentLoaded', () => {
  let m = document.querySelector('meta[name=viewport]');
  if (!m) { m = document.createElement('meta'); m.name = 'viewport';
    m.content = 'width=device-width,initial-scale=1'; document.head.append(m); }
  m.content += ',maximum-scale=1,user-scalable=no';
});
"""

// MARK: - Browser: navigation, popups, dialogs, downloads
@MainActor
final class Browser: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let webView: WKWebView
    private var files: [ObjectIdentifier: URL] = [:]

    init(url: URL) {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.userContentController.addUserScript(
            WKUserScript(source: injected, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        webView = BarlessWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        webView.scrollView.keyboardDismissMode = .interactive
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        if let url = action.request.url,
           ["tel", "mailto", "sms", "facetime", "itms-apps"].contains(url.scheme ?? "") {
            await UIApplication.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let header = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return !response.canShowMIMEType || header.hasPrefix("attachment") ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let docs = URL.documentsDirectory
        var file = docs.appending(path: suggestedFilename)
        if FileManager.default.fileExists(atPath: file.path()) {
            file = docs.appending(path: "\(UUID().uuidString.prefix(6))-\(suggestedFilename)")
        }
        files[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = files.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = webView
        top?.present(sheet, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        showError("Download failed", error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        if code != NSURLErrorCancelled && code != 102 { showError("Can’t open page", error.localizedDescription) }
    }

    // target="_blank" links open in place
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        showError(frame.securityOrigin.host, message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let top else { return false }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            top.present(alert, animated: true)
        }
    }

    private var top: UIViewController? {
        var vc = webView.window?.rootViewController
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    private func showError(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top?.present(alert, animated: true)
    }
}
