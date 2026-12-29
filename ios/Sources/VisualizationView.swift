import SwiftUI
import WebKit

struct VisualizationView: View {
  let spec: Visualization
  let file: ChatFile
  @EnvironmentObject private var client: Client
  @StateObject private var page = DiagramPage()
  @State private var expanded = false
  @State private var wide: Bool?
  @State private var attempt = 0
  @State private var progress = FileProgress("正在加载图表")

  private var title: String {
    if let title = spec.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      return title
    }
    return "交互图表"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Label(title, systemImage: "chart.xyaxis.line").lineLimit(2)
        Spacer()
        if page.height != nil {
          Button {
            expanded = true
          } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }.accessibilityLabel("放大查看")
        }
      }
      .font(.subheadline.weight(.medium)).padding(.leading, 12).padding(.trailing, 4)
      .frame(minHeight: 44)
      if let failure = page.failure {
        VStack(alignment: .leading, spacing: 8) {
          Text(failure).foregroundStyle(.secondary)
          Button("重试") { attempt += 1 }
        }.font(.callout).padding([.horizontal, .bottom], 12)
      } else if let webView = page.webView {
        // Move the same page to the cover so control selections survive.
        Group {
          if expanded {
            Color.clear
          } else {
            DiagramBrowser(webView: webView, expanded: false, wide: false)
          }
        }
        .frame(height: min(page.height ?? 96, 480))
        .overlay {
          if page.height == nil {
            ProgressView("正在绘制图表…")
              .task {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled, page.height == nil { page.fail() }
              }
          }
        }
        if let height = page.height, height > 480 {
          Button("展开完整图表") { expanded = true }
            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
        }
      } else {
        FileProgress.Bar(step: progress).padding(.horizontal, 12).frame(minHeight: 96)
      }
    }
    .background(Color.paper).clipShape(.rect(cornerRadius: 14))
    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.18)))
    .buttonStyle(.borderless)
    .onChange(of: client.online) { _, online in
      if online && page.failure != nil { attempt += 1 }
    }
    .task(id: attempt) {
      guard page.webView == nil else { return }
      page.failure = nil
      do {
        let html = try await client.visualization(file) { progress = $0 }
        try Task.checkCancellation()
        try page.load(html)
      } catch {
        if !Task.isCancelled { page.failure = error.localizedDescription }
      }
    }
    .fullScreenCover(isPresented: $expanded) {
      let isWide = wide ?? (spec.mode == "wide")
      NavigationStack {
        Group {
          if let webView = page.webView {
            DiagramBrowser(webView: webView, expanded: true, wide: isWide)
              .id(isWide)
          } else {
            Text(page.failure ?? "无法显示图表")
          }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button(isWide ? "适应屏幕" : "宽屏查看") { wide = !isWide }
          }
          ToolbarItem(placement: .confirmationAction) { Button("完成") { expanded = false } }
        }
      }
    }
  }
}

private struct DiagramBrowser: UIViewRepresentable {
  let webView: WKWebView
  let expanded: Bool
  let wide: Bool

  func makeUIView(context: Context) -> WKWebView {
    webView.scrollView.isScrollEnabled = expanded
    webView.scrollView.pinchGestureRecognizer?.isEnabled = expanded
    webView.scrollView.setZoomScale(1, animated: false)
    webView.scrollView.setContentOffset(.zero, animated: false)
    let width = wide ? "max(100%, 1024px)" : "100%"
    webView.evaluateJavaScript("document.querySelector('iframe').style.width = '\(width)'")
    return webView
  }

  func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
private final class DiagramPage: NSObject, ObservableObject, WKNavigationDelegate {
  @Published var webView: WKWebView?
  @Published var failure: String?
  @Published var height: CGFloat?

  // The untrusted fragment lives in an opaque, scripts-only frame. No file
  // base URL, persistent cookies, app actions or credentials enter WebKit.
  func load(_ html: String) throws {
    guard let url = Bundle.main.url(forResource: "Visualization", withExtension: "html") else {
      throw Failure("无法加载图表模板。")
    }
    let frame = try String(contentsOf: url, encoding: .utf8)
      .replacingOccurrences(of: "<!-- fragment -->", with: html)
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "<", with: "&lt;")
    let document = """
      <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
      <meta name="referrer" content="no-referrer">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src 'self';
        base-uri 'none'; form-action 'none'; img-src data: blob:; font-src data:;
        style-src 'unsafe-inline' https://persistent.oaistatic.com/plugins/visualize/charts/;
        script-src 'unsafe-inline' https://persistent.oaistatic.com/plugins/visualize/charts/">
      <style>:root{color-scheme:light dark}body{margin:0}iframe{border:0;display:block;width:100%}</style>
      <iframe sandbox="allow-scripts" title="交互图表" srcdoc="\(frame)"></iframe>
      """
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let content = config.userContentController
    let handler = HeightHandler()
    handler.page = self
    content.add(handler, contentWorld: .defaultClient, name: "diagramSize")
    let observe = """
      if (window !== top) {
        const resize = new ResizeObserver(() => {
          window.webkit.messageHandlers.diagramSize.postMessage(Math.ceil(document.body.getBoundingClientRect().height));
        });
        resize.observe(document.body);
      }
      """
    content.addUserScript(
      WKUserScript(
        source: observe, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient)
    )
    let view = WKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = self
    view.allowsLinkPreview = false
    view.isOpaque = false
    view.loadHTMLString(document, baseURL: nil)
    webView = view
  }

  // Only our isolated content world can report the frame's measured height.
  private final class HeightHandler: NSObject, WKScriptMessageHandler {
    weak var page: DiagramPage?
    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard let page, let view = page.webView, view === message.webView,
        !message.frameInfo.isMainFrame, let pixels = message.body as? Int
      else { return }
      let height = min(16000, max(44, pixels))
      view.evaluateJavaScript("document.querySelector('iframe').height = \(height)")
      page.height = CGFloat(height)
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    let initial = action.targetFrame?.isMainFrame == true ? "about:blank" : "about:srcdoc"
    let allowed =
      action.targetFrame != nil && action.navigationType == .other
      && action.request.url?.absoluteString == initial
    decisionHandler(allowed ? .allow : .cancel)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if webView === self.webView { fail() }
  }

  func fail() {
    webView = nil
    height = nil
    failure = "暂时无法显示图表，请重试。"
  }
}
