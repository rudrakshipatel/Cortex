import SwiftUI
import WebKit

// =============================================================================
// Simulator — talking patient avatar (SVG + JS, hosted in a WKWebView).
//
// Each character is an animated SVG (blink + procedural mouth) bundled as an HTML
// file (patient-1.html … patient-12.html). The page exposes `setSpeaking(bool)`
// — we call it so the MOUTH moves only while the patient is actually speaking.
// Transparent background so it sits on the warm Simulator surface.
// =============================================================================

// MARK: - Whether decorative animations on this screen should run

private struct CXAnimationsLiveKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// False for screens the player can't see (a hidden tab kept alive, a page
    /// under a full-screen cover). Continuous decorative animations pause.
    var cxAnimationsLive: Bool {
        get { self[CXAnimationsLiveKey.self] }
        set { self[CXAnimationsLiveKey.self] = newValue }
    }
}

struct SimAvatarWebView: UIViewRepresentable {
    /// Bundled HTML resource name (without extension): "patient-1" … "patient-12".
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
        // Unseen (hidden tab / under a cover): hide the web view so WebKit stops
        // animating the SVG character in the background.
        let live = context.environment.cxAnimationsLive
        if web.isHidden == live { web.isHidden = !live }
        context.coordinator.desiredSpeaking = speaking
        if context.coordinator.loadedName != htmlName {
            context.coordinator.loadedName = htmlName
            context.coordinator.pageReady = false
            load(htmlName, into: web)   // didFinish re-sends the speaking state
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
        /// Last state sent to the page. `updateUIView` runs on every parent
        /// re-render (the encounter re-renders at least once a second); only a
        /// real change crosses into the web process.
        private var appliedSpeaking: Bool?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageReady = true
            appliedSpeaking = nil
            apply(to: webView)
        }

        /// Push the current speaking state into the page (once it's loaded).
        func apply(to web: WKWebView) {
            guard pageReady, appliedSpeaking != desiredSpeaking else { return }
            appliedSpeaking = desiredSpeaking
            web.evaluateJavaScript("window.setSpeaking && window.setSpeaking(\(desiredSpeaking ? "true" : "false"));",
                                   completionHandler: nil)
        }
    }
}
