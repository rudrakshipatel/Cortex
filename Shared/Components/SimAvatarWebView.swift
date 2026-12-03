import SwiftUI
import WebKit

// =============================================================================
// Simulator — talking patient avatar (SVG + JS, hosted in a WKWebView).
//
// Each character is an animated SVG (blink + procedural mouth) bundled as an HTML
// file (patient-boy.html / patient-girl.html). The page exposes `setSpeaking(bool)`
// — we call it so the MOUTH moves only while the patient is actually speaking.
// Transparent background so it sits on the warm Simulator surface.
// =============================================================================

struct SimAvatarWebView: UIViewRepresentable {
    /// Bundled HTML resource name (without extension): "patient-boy" / "patient-girl".
    let htmlName: String
    /// True while the patient's reply audio is playing → mouth animates.
    var speaking: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        context.coordinator.loadedName = htmlName
        load(htmlName, into: web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.desiredSpeaking = speaking
        if context.coordinator.loadedName != htmlName {
            context.coordinator.loadedName = htmlName
            context.coordinator.pageReady = false
            load(htmlName, into: web)
        }
        context.coordinator.apply(to: web)
    }

    private func load(_ name: String, into web: WKWebView) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "html") else { return }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var pageReady = false
        var desiredSpeaking = false
        var loadedName: String?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageReady = true
            apply(to: webView)
        }

        /// Push the current speaking state into the page (once it's loaded).
        func apply(to web: WKWebView) {
            guard pageReady else { return }
            web.evaluateJavaScript("window.setSpeaking && window.setSpeaking(\(desiredSpeaking ? "true" : "false"));",
                                   completionHandler: nil)
        }
    }
}
