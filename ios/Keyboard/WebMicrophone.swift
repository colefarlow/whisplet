import UIKit
import WebKit

/// One utterance of microphone audio, captured by WebKit because iOS stops audio engines inside keyboards.
/// The page is local, keeps nothing and loads nothing. Loading it does not open the microphone.
@MainActor
final class WebMicrophone: NSObject {
    enum Event { case audio(Data), ended }
    private static let host = "inline.whisplet.invalid" // Reserved name: secure context, never resolvable.
    private static let base = URL(string: "https://\(host)/")!
    private let webView: WKWebView
    private let handler: (WebMicrophone, Event) -> Void
    /// Asked last, when WebKit is about to open the microphone.
    private let mayOpen: () -> Bool
    private var loaded = false, ready = false, closed = false
    /// True from the person's tap until the one permission answer it pays for.
    private var tapped = false

    init(in view: UIView, mayOpen: @escaping () -> Bool, handler: @escaping (WebMicrophone, Event) -> Void) {
        self.handler = handler
        self.mayOpen = mayOpen
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // WebKit throttles a hidden or detached page, so it stays in the keyboard, invisible and inert.
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        super.init()
        configuration.userContentController.add(MessageRelay(self), name: "mic")
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        webView.uiDelegate = self
        webView.navigationDelegate = self
        view.insertSubview(webView, at: 0)
        webView.loadHTMLString(Self.page(nonce: UUID().uuidString), baseURL: Self.base)
    }

    func start() {
        tapped = true
        if ready { run("begin(); 0") }
    }

    func beat() { run("beat = performance.now(); 0") }

    /// Audio already posted arrives before the completion, so the last words are kept.
    func stop(_ completion: @escaping @MainActor () -> Void) {
        tapped = false
        webView.evaluateJavaScript("halt()") { _, _ in completion() }
    }

    /// Stops through the page and through WebKit, so a hung page cannot hold the microphone.
    func close() {
        guard !closed else { return }
        closed = true
        tapped = false
        run("halt()")
        webView.setMicrophoneCaptureState(.none)
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.removeFromSuperview()
    }

    private func run(_ script: String) { webView.evaluateJavaScript(script, completionHandler: nil) }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard !closed, Self.isLocal(message.frameInfo) else { return }
        if let encoded = message.body as? String {
            guard encoded.utf8.count <= 65_536, let data = Data(base64Encoded: encoded) else { return }
            handler(self, .audio(data))
        } else if message.body as? Int == 1 {
            ready = true
            if tapped { run("begin(); 0") }
        } else { handler(self, .ended) }
    }

    private static func isLocal(_ frame: WKFrameInfo) -> Bool { frame.isMainFrame && isLocal(frame.securityOrigin) }
    private static func isLocal(_ origin: WKSecurityOrigin) -> Bool {
        origin.`protocol` == "https" && origin.host == host && (origin.port == 0 || origin.port == 443)
    }

    /// Posts 1 when loaded, 0 when capture ends by itself, and base64 PCM (16 kHz mono Int16) in between.
    private static func page(nonce: String) -> String { """
    <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-\(nonce)'; base-uri 'none'; form-action 'none'">
    <script nonce="\(nonce)">
    const send = value => webkit.messageHandlers.mic.postMessage(value);
    let run = 0, beat = 0, clean = () => {};
    function halt() { run++; const last = clean; clean = () => {}; last(); return 0; }
    async function begin() {
      halt();
      const id = run, lost = () => { if (id === run) { halt(); send(0); } };
      let stream, context, node, watch;
      clean = () => {
        clearInterval(watch);
        if (node) node.onaudioprocess = null;
        if (stream) for (const track of stream.getTracks()) { track.onended = track.onmute = null; track.stop(); }
        if (context) { context.onstatechange = null; context.close().catch(() => {}); }
      };
      beat = performance.now();
      watch = setInterval(() => { if (performance.now() - beat > 3000) lost(); }, 500);
      try {
        if (navigator.audioSession) navigator.audioSession.type = 'play-and-record';
        const opened = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }, video: false });
        if (id !== run) { for (const track of opened.getTracks()) track.stop(); return; }
        stream = opened;
        for (const track of stream.getTracks()) track.onended = track.onmute = lost;
        context = new AudioContext();
        await context.resume();
        if (id !== run) return;
        context.onstatechange = () => { if (context.state !== 'running') lost(); };
        const rate = context.sampleRate;
        let phase = 0, sum = 0, count = 0, value = 0;
        node = context.createScriptProcessor(2048, 1, 1);
        node.onaudioprocess = event => {
          const out = [];
          for (const sample of event.inputBuffer.getChannelData(0)) {
            sum += sample; count++; phase += 16000;
            while (phase >= rate) {
              phase -= rate;
              if (count) { value = Math.max(-1, Math.min(1, sum / count)) * 32767; sum = count = 0; }
              out.push(value);
            }
          }
          send(btoa(String.fromCharCode(...new Uint8Array(new Int16Array(out).buffer))));
        };
        context.createMediaStreamSource(stream).connect(node);
        node.connect(context.destination);
      } catch { lost(); }
    }
    addEventListener('pagehide', halt);
    send(1);
    </script>
    """ }
}

extension WebMicrophone: WKUIDelegate, WKNavigationDelegate {
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let allowed = tapped && !closed && type == .microphone && Self.isLocal(origin) && Self.isLocal(frame) && mayOpen()
        tapped = false
        decisionHandler(allowed ? .grant : .deny)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let first = !loaded && action.targetFrame?.isMainFrame == true && action.request.url == Self.base
        if first { loaded = true }
        decisionHandler(first ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if !closed { handler(self, .ended) }
    }
}

/// WebKit keeps its message handler alive; this keeps it from keeping the microphone alive too.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    private weak var target: WebMicrophone?
    init(_ target: WebMicrophone) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { target?.receive(message) }
}
