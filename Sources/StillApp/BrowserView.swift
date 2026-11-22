import SwiftUI
import WebKit
import StillCore

@MainActor final class BrowserController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var status = "Preparing request blocking…"
    @Published var ready = false
    @Published var address = "https://www.apple.com"
    @Published var blocked = false
    @Published var loading = false
    @Published var canGoBack = false
    let webView: WKWebView
    private var engine: PolicyEngine?
    private var policy = Policy()
    private var generation = UUID()
    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        super.init(); webView.navigationDelegate = self; webView.uiDelegate = self
    }
    func configure(pack: ListPack?, policy: Policy, hideMedia: Bool) async {
        let token = UUID(); generation = token; ready = false; webView.stopLoading()
        // Remember an open page so it can reopen under the new rules once they are installed.
        let previous = webView.url.flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        // Remove the prior document while a changed policy compiles. No unfiltered first load.
        webView.loadHTMLString(Self.placeholder("Preparing local protection…", "Category rules are being installed. Nothing loads until they are ready."), baseURL: nil)
        guard let pack else { status = "No trusted category pack. Browsing is unavailable."; return }
        status = "Preparing request blocking…"; blocked = false
        self.policy = policy; engine = PolicyEngine(index: pack.index)
        do {
            let batches = try BrowserRules.batches(pack: pack, policy: policy, hideMedia: hideMedia)
            var lists: [WKContentRuleList] = []
            for batch in batches {
                let id = "still-" + ListStore.digest(Data(batch.utf8))
                let cached = try? await WKContentRuleListStore.default().contentRuleList(forIdentifier: id)
                let list: WKContentRuleList
                if let cached { list = cached }
                else { guard let compiled = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: id, encodedContentRuleList: batch) else { throw ListError.invalid("WebKit returned no rule list") }; list = compiled }
                guard generation == token else { return }
                lists.append(list)
            }
            webView.configuration.userContentController.removeAllContentRuleLists()
            for list in lists { webView.configuration.userContentController.add(list) }
            guard generation == token else { return }
            ready = true; status = "Request rules ready · only this OpenBrick browser · private session"
            if let previous { webView.load(URLRequest(url: previous)) }
            else { webView.loadHTMLString(Self.placeholder("Ready when you are.", "Enter an address above. Listed sites and their resources are blocked before they load. This session keeps no history."), baseURL: nil) }
            if CommandLine.arguments.contains("--fixture-ui"), CommandLine.arguments.contains("browser-deny") {
                self.policy.exceptions.append(try ExceptionRule(host: "adult.fixture.test", action: .block))
                address = "https://adult.fixture.test/"; open()
            }
        } catch {
            status = "Rules could not be installed. Browsing remains unavailable."
            webView.loadHTMLString(Self.placeholder("Browsing is unavailable.", "Request rules could not be installed, so nothing will load. Try again after restarting OpenBrick."), baseURL: nil)
        }
    }
    /// Inert local page in Still's palette. Static text only; it never loads external resources.
    static func placeholder(_ title: String, _ body: String) -> String {
        "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head><body style='margin:0;font:-apple-system-body;font-family:system-ui;background:#fff;color:#1a3d33;display:flex;align-items:center;justify-content:center;min-height:90vh;text-align:center'><div style='max-width:300px;padding:24px'><div style='font:600 22px ui-serif,Georgia,serif;margin-bottom:10px'>\(title)</div><div style='font-size:15px;line-height:1.45;color:#66736a'>\(body)</div></div></body></html>"
    }
    func open() {
        guard ready else { return }
        let text = address.contains("://") ? address : "https://" + address
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil, url.host != nil else { status = "Enter a valid website address, such as apple.com."; blocked = false; return }
        blocked = false; webView.load(URLRequest(url: url))
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Internal inert preparation document never loads external resources.
        if navigationAction.request.url?.scheme == "about" { decisionHandler(.allow); return }
        guard ready, let url = navigationAction.request.url, ["https", "http"].contains(url.scheme ?? ""), let host = url.host, let engine else { decisionHandler(.cancel); return }
        let result = engine.decide(host, policy: policy)
        if result.action == .block {
            status = (result.reason.hasPrefix("Blocked") ? result.reason : "Blocked · " + result.reason) + " · " + host; blocked = true; decisionHandler(.cancel)
            // Top-level blocks get a calm local page instead of a blank or stale view.
            if navigationAction.targetFrame?.isMainFrame ?? true {
                let safeHost = host.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "").replacingOccurrences(of: "&", with: "")
                webView.loadHTMLString(Self.placeholder("This site is blocked.", "\(safeHost) · \(result.reason). Nothing from it was loaded. You can change this in Exceptions."), baseURL: nil)
            }
        }
        else if navigationAction.targetFrame == nil { decisionHandler(.cancel); webView.load(navigationAction.request) }
        else { decisionHandler(.allow) }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false; canGoBack = webView.canGoBack
        // A cancelled navigation is either a policy block (status already set) or a superseded load.
        if (error as NSError).code == NSURLErrorCancelled { return }
        status = "Page unavailable or blocked by a request rule. No page data was uploaded."
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { if webView.url?.scheme != "about" { loading = true } }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false; canGoBack = webView.canGoBack
        if ready, let url = webView.url, url.scheme != "about" {
            address = url.absoluteString; blocked = false
            status = "Request rules ready · only this OpenBrick browser · private session"
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false; canGoBack = webView.canGoBack }
}

struct StillBrowserView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var browser = BrowserController()
    @State private var hideMedia = false
    @State private var showDetails = false
    @FocusState private var addressFocused: Bool
    var identity: String {
        let encoded = (try? PolicyFingerprint.value(model.policy)) ?? "invalid"
        let expired = model.policy.exceptions.filter { $0.expiresAt.map { $0 <= model.clock } == true }.count
        return encoded + (model.pack?.revision ?? "missing") + String(model.policy.schedule.active(at: model.clock)) + String(model.recoveryActive) + String(expired) + String(hideMedia)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.backward").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.borderless).disabled(!browser.canGoBack).accessibilityLabel("Back")
                TextField("Website address", text: $browser.address)
                    .textFieldStyle(.roundedBorder).focused($addressFocused)
                    .onSubmit { addressFocused = false; browser.open() }.submitLabel(.go)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.URL)
                    #endif
                    .accessibilityLabel("Website address")
                Button { addressFocused = false; browser.open() } label: { Text("Open").font(StillDesign.Typeface.label).frame(minHeight: 44) }
                    .buttonStyle(.bordered).disabled(!browser.ready)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !browser.ready || browser.loading { ProgressView().controlSize(.small) }
                Text(browser.status).font(StillDesign.Typeface.note).foregroundStyle(browser.blocked ? Palette.amber : Palette.pine).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("browser-status")
                Spacer(minLength: 0)
                Button { withAnimation(StillDesign.Motion.standard) { showDetails.toggle() } } label: { Image(systemName: "info.circle").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.borderless).accessibilityLabel(showDetails ? "Hide browser details" : "How this browser protects you")
            }
            if browser.blocked {
                Button { model.screen = .exceptions } label: { Text("Review exceptions").font(StillDesign.Typeface.label).frame(minHeight: 44) }
                    .buttonStyle(.bordered)
            }
            if showDetails {
                Banner(title: "Blocks requests before they load", detail: "Category rules cover pages and resources inside this private browser. Unknown-site sensitivity applies to page and frame navigation; unknown resource hosts remain a gap. Other browsers and apps need separately activated native protection.")
            }
                Toggle("Prevent all image and video requests in this browser", isOn: $hideMedia).font(StillDesign.Typeface.note)
            BrowserSurface(webView: browser.webView).frame(minHeight: compactMinimum)
                .overlay { Rectangle().strokeBorder(Palette.line, lineWidth: 1) }
        }.task(id: identity) { await browser.configure(pack: model.pack, policy: model.policy, hideMedia: hideMedia) }
    }
    var compactMinimum: CGFloat {
        #if os(iOS)
        return 240
        #else
        return 500
        #endif
    }
}
#if os(macOS)
struct BrowserSurface: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
struct BrowserSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
