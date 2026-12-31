import SwiftUI
import WebKit

/// 앱 안에서 claude.ai에 로그인하고 세션 키를 찾는다.
struct LoginWebView: NSViewRepresentable {
    typealias Coordinator = LoginWebViewCoordinator

    var onSessionKeyFound: (String) -> Void
    var onError: (String) -> Void
    var onStatusChanged: (String) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 브라우저나 CLI의 계정과 섞이지 않게 열 때마다 빈 저장소를 쓴다.
        config.websiteDataStore = .nonPersistent()

        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

        let cookieStore = config.websiteDataStore.httpCookieStore
        context.coordinator.registerCookieStore(cookieStore)

        webView.load(URLRequest(url: URL(string: "https://claude.ai/login")!))
        return webView
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: LoginWebViewCoordinator) {
        // 로그인 창을 닫거나 뒤로 가면 Google 로그인 팝업도 함께 닫는다.
        coordinator.closePopup()
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
        nsView.stopLoading()
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        LoginWebViewCoordinator(parent: self)
    }
}
