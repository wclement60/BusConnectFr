import SwiftUI
import WebKit

/// Contenu HTML TipTap (images cliquables → visionneuse plein écran).
struct BlogHTMLView: UIViewRepresentable {
    let html: String
    let isDark: Bool
    @Binding var contentHeight: CGFloat
    var onImageTap: ((URL) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        let userContent = config.userContentController
        userContent.add(context.coordinator, name: "blogBridge")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.alwaysBounceHorizontal = false
        // Empêche le HTML de déborder (largeur + hauteur) hors de la carte article.
        webView.clipsToBounds = true
        webView.scrollView.clipsToBounds = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 15.0, *) {
            webView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            webView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        #if DEBUG
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        #endif
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        let document = BlogHTML.wrappedDocument(bodyHTML: html, isDark: isDark)
        if context.coordinator.lastDocument != document {
            context.coordinator.lastDocument = document
            context.coordinator.pendingHeightUpdates = 0
            webView.loadHTMLString(document, baseURL: URL(string: Config.supabaseURL))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "blogBridge")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: BlogHTMLView
        var lastDocument: String?
        var pendingHeightUpdates = 0

        init(parent: BlogHTMLView) {
            self.parent = parent
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "blogBridge",
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }

            if type == "height" {
                let height: CGFloat
                if let number = body["height"] as? CGFloat {
                    height = number
                } else if let number = body["height"] as? Double {
                    height = CGFloat(number)
                } else if let number = body["height"] as? Int {
                    height = CGFloat(number)
                } else {
                    return
                }
                DispatchQueue.main.async {
                    let next = max(40, ceil(height))
                    if abs(self.parent.contentHeight - next) > 1 {
                        self.parent.contentHeight = next
                    }
                }
            } else if type == "image",
                      let urlString = body["url"] as? String,
                      let url = URL(string: urlString) {
                DispatchQueue.main.async {
                    self.parent.onImageTap?(url)
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let script = """
            (function() {
              function postHeight() {
                var body = document.body;
                var html = document.documentElement;
                var h = Math.ceil(Math.max(
                  body ? body.scrollHeight : 0,
                  body ? body.offsetHeight : 0,
                  html ? html.scrollHeight : 0,
                  html ? html.offsetHeight : 0
                ));
                window.webkit.messageHandlers.blogBridge.postMessage({type:'height', height:h});
              }
              document.querySelectorAll('img').forEach(function(img) {
                img.style.cursor = 'pointer';
                img.addEventListener('click', function(e) {
                  e.preventDefault();
                  var src = img.currentSrc || img.src;
                  if (src) {
                    window.webkit.messageHandlers.blogBridge.postMessage({type:'image', url:src});
                  }
                });
                if (!img.complete) {
                  img.addEventListener('load', postHeight);
                  img.addEventListener('error', postHeight);
                }
              });
              postHeight();
              setTimeout(postHeight, 80);
              setTimeout(postHeight, 250);
              setTimeout(postHeight, 700);
            })();
            """
            webView.evaluateJavaScript(script, completionHandler: nil)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
