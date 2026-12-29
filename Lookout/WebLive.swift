import SwiftUI
import WebKit

/// Live video over the same connection Frigate's own web page uses
/// (go2rtc behind Frigate's address): MSE first, then WebRTC.
/// When neither starts, the view shows refreshing still pictures instead.
@MainActor
final class WebLive: NSObject, ObservableObject {
    enum Phase { case connecting, playing, failed }

    @Published private(set) var phase = Phase.connecting
    @Published private(set) var size = CGSize.zero
    @Published private(set) var mode = ""
    @Published private(set) var codecs = ""
    @Published private(set) var reason = ""
    let webView: WKWebView
    private var generation = 0

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.configuration.userContentController.add(MessageRelay(self), name: "live")
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = false
    }

    func start(_ client: FrigateClient, stream: String, muted: Bool) {
        generation += 1
        let mine = generation
        phase = .connecting
        size = .zero
        reason = ""
        guard let base = client.base,
              let mse = client.socketURL("live/mse/api/ws", stream: stream),
              let rtc = client.socketURL("live/webrtc/api/ws", stream: stream) else {
            phase = .failed
            reason = "not connected"
            return
        }
        Task {
            await client.shareCookies(with: webView.configuration.websiteDataStore.httpCookieStore)
            guard mine == generation else { return }
            webView.loadHTMLString(Self.page(mse: mse, rtc: rtc, muted: muted), baseURL: base)
        }
    }

    func stop() {
        generation += 1
        webView.loadHTMLString("<html><body style=\"background:#000\"></body></html>", baseURL: nil)
        phase = .connecting
        size = .zero
    }

    func setMuted(_ muted: Bool) { run("setMuted(\(muted))") }
    func pause() { run("pauseVideo()") }
    func resume() { run("resumeVideo()") }
    func pictureInPicture() { run("togglePip()") }
    func fullScreen() { run("fullScreen()") }

    private func run(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    fileprivate func received(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "connecting":
            phase = .connecting
        case "playing":
            phase = .playing
            size = CGSize(width: (message["width"] as? NSNumber)?.doubleValue ?? 0,
                          height: (message["height"] as? NSNumber)?.doubleValue ?? 0)
            mode = message["mode"] as? String ?? ""
            codecs = message["codecs"] as? String ?? ""
        case "failed":
            phase = .failed
            reason = message["reason"] as? String ?? ""
        default:
            break
        }
    }

    private static func literal(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    private static func page(mse: String, rtc: String, muted: Bool) -> String {
        """
        <!doctype html>
        <html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}video{width:100%;height:100%;object-fit:contain;background:#000}</style>
        </head><body>
        <video id="v" playsinline autoplay muted></video>
        <script>
        const MSE_URL = \(literal(mse)), RTC_URL = \(literal(rtc));
        const CODECS = ['avc1.640029','avc1.64002A','avc1.640033','hvc1.1.6.L153.B0','mp4a.40.2','mp4a.40.5','flac','opus'];
        const video = document.getElementById('v');
        video.muted = \(muted);
        let ws = null, pc = null, mode = '', codecs = '', reported = false, finished = false;
        let attempt = 0, timer = null, userPaused = false;
        const plan = ['mse', 'webrtc'];

        function post(msg) { try { window.webkit.messageHandlers.live.postMessage(msg); } catch (e) {} }

        function report() {
          if (video.videoWidth > 0 && video.videoHeight > 0) {
            reported = true;
            post({type: 'playing', width: video.videoWidth, height: video.videoHeight, mode: mode, codecs: codecs});
          }
        }
        video.addEventListener('resize', report);
        video.addEventListener('loadedmetadata', report);
        video.addEventListener('playing', report);
        video.addEventListener('canplay', () => { if (!userPaused) video.play().catch(() => {}); });

        function cleanup() {
          if (ws) { ws.onopen = null; ws.onclose = null; ws.onmessage = null; try { ws.close(); } catch (e) {} ws = null; }
          if (pc) { pc.onconnectionstatechange = null; try { pc.close(); } catch (e) {} pc = null; }
          try { video.pause(); } catch (e) {}
          video.removeAttribute('src');
          video.srcObject = null;
          try { video.load(); } catch (e) {}
        }

        function next(reason) {
          if (finished) return;
          cleanup();
          clearTimeout(timer);
          reported = false;
          if (attempt >= plan.length) { finished = true; post({type: 'failed', reason: reason || 'no video'}); return; }
          const kind = plan[attempt++];
          let ok = false;
          try { ok = kind === 'mse' ? startMSE() : startRTC(); } catch (e) { reason = String(e); }
          if (!ok) { next(reason || (kind + ' not available')); return; }
          timer = setTimeout(() => { if (!reported) next(kind + ' timed out'); }, 10000);
        }

        function lost(reason) {
          if (finished) return;
          if (reported) {
            reported = false;
            attempt = 0;
            post({type: 'connecting'});
            clearTimeout(timer);
            timer = setTimeout(() => next(reason), 1500);
          } else {
            next(reason);
          }
        }

        function startMSE() {
          const MS = window.ManagedMediaSource || window.MediaSource;
          if (!MS) return false;
          mode = window.ManagedMediaSource ? 'MSE' : 'MSE (classic)';
          codecs = '';
          const ms = new MS();
          if (window.ManagedMediaSource) {
            video.disableRemotePlayback = true;
            video.srcObject = ms;
          } else {
            video.src = URL.createObjectURL(ms);
          }
          ms.addEventListener('sourceopen', () => {
            const supported = CODECS.filter(c => MS.isTypeSupported('video/mp4; codecs="' + c + '"')).join();
            let sb = null, queue = [];
            const pump = () => {
              if (!sb || sb.updating) return;
              try {
                if (queue.length) {
                  let size = 0;
                  for (const b of queue) size += b.byteLength;
                  const data = new Uint8Array(size);
                  let at = 0;
                  for (const b of queue) { data.set(new Uint8Array(b), at); at += b.byteLength; }
                  queue = [];
                  sb.appendBuffer(data);
                  return;
                }
                if (sb.buffered.length) {
                  const end = sb.buffered.end(sb.buffered.length - 1);
                  const start = sb.buffered.start(0);
                  if (!userPaused && (video.currentTime < start || end - video.currentTime > 4)) {
                    video.currentTime = Math.max(start, end - 0.5);
                  }
                  if (end - start > 40) sb.remove(start, end - 20);
                }
              } catch (e) {}
            };
            ws = new WebSocket(MSE_URL);
            ws.binaryType = 'arraybuffer';
            ws.onopen = () => ws.send(JSON.stringify({type: 'mse', value: supported}));
            ws.onmessage = ev => {
              if (typeof ev.data === 'string') {
                let msg;
                try { msg = JSON.parse(ev.data); } catch (e) { return; }
                if (msg.type === 'mse') {
                  codecs = msg.value;
                  try {
                    sb = ms.addSourceBuffer(msg.value);
                    sb.mode = 'segments';
                    sb.addEventListener('updateend', pump);
                  } catch (e) { next('codec ' + msg.value); return; }
                  video.play().catch(() => {});
                } else if (msg.type === 'error') {
                  next(String(msg.value));
                }
                return;
              }
              queue.push(ev.data);
              pump();
            };
            ws.onclose = () => lost('mse closed');
          }, {once: true});
          return true;
        }

        function startRTC() {
          if (!window.RTCPeerConnection) return false;
          mode = 'WebRTC';
          codecs = '';
          pc = new RTCPeerConnection({bundlePolicy: 'max-bundle', iceServers: [{urls: 'stun:stun.l.google.com:19302'}]});
          const stream = new MediaStream();
          video.srcObject = stream;
          pc.ontrack = ev => { stream.addTrack(ev.track); video.play().catch(() => {}); };
          pc.onconnectionstatechange = () => {
            if (pc && (pc.connectionState === 'failed' || pc.connectionState === 'disconnected')) lost('webrtc ' + pc.connectionState);
          };
          ws = new WebSocket(RTC_URL);
          ws.onopen = async () => {
            pc.onicecandidate = ev => {
              if (ws && ws.readyState === 1) ws.send(JSON.stringify({type: 'webrtc/candidate', value: ev.candidate ? ev.candidate.candidate : ''}));
            };
            pc.addTransceiver('video', {direction: 'recvonly'});
            pc.addTransceiver('audio', {direction: 'recvonly'});
            try {
              const offer = await pc.createOffer();
              await pc.setLocalDescription(offer);
              ws.send(JSON.stringify({type: 'webrtc/offer', value: offer.sdp}));
            } catch (e) { next('offer ' + e); }
          };
          ws.onmessage = ev => {
            let msg;
            try { msg = JSON.parse(ev.data); } catch (e) { return; }
            if (!pc) return;
            if (msg.type === 'webrtc/answer') {
              pc.setRemoteDescription({type: 'answer', sdp: msg.value}).catch(e => next('answer ' + e));
            } else if (msg.type === 'webrtc/candidate' && msg.value) {
              pc.addIceCandidate({candidate: msg.value, sdpMid: '0'}).catch(() => {});
            } else if (msg.type === 'error') {
              next(String(msg.value));
            }
          };
          ws.onclose = () => { if (!reported) next('webrtc closed'); };
          return true;
        }

        function setMuted(m) { video.muted = m; if (!m && !userPaused) video.play().catch(() => {}); }
        function pauseVideo() { userPaused = true; video.pause(); }
        function resumeVideo() {
          userPaused = false;
          try {
            const b = video.buffered;
            if (b && b.length) video.currentTime = Math.max(b.start(0), b.end(b.length - 1) - 0.3);
          } catch (e) {}
          video.play().catch(() => {});
        }
        function togglePip() {
          try {
            if (video.webkitSupportsPresentationMode && video.webkitSupportsPresentationMode('picture-in-picture')) {
              video.webkitSetPresentationMode(video.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
            } else if (document.pictureInPictureElement) {
              document.exitPictureInPicture();
            } else {
              video.requestPictureInPicture();
            }
          } catch (e) {}
        }
        function fullScreen() {
          try { if (video.webkitEnterFullscreen) video.webkitEnterFullscreen(); else video.requestFullscreen(); } catch (e) {}
        }

        post({type: 'connecting'});
        next('');
        </script>
        </body></html>
        """
    }
}

/// Keeps the web view from holding on to its owner.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var target: WebLive?

    init(_ target: WebLive) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { target?.received(body) }
    }
}

struct WebVideoView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        holder.backgroundColor = .black
        holder.clipsToBounds = true
        return holder
    }

    func updateUIView(_ holder: UIView, context: Context) {
        guard webView.superview !== holder else { return }
        webView.removeFromSuperview()
        webView.frame = holder.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(webView)
    }
}

/// Live picture: video once it starts, a refreshing still until then or if it cannot start.
struct LiveVideo: View {
    @ObservedObject var live: WebLive
    let camera: String
    var paused = false

    var body: some View {
        ZStack {
            WebVideoView(webView: live.webView)
            if live.phase != .playing {
                Snapshot(camera: camera, interval: live.phase == .failed ? 0.5 : 2, paused: paused)
                if live.phase == .connecting { ProgressView().tint(.white) }
            }
        }
        .background(.black)
    }
}

extension FrigateClient {
    /// Websocket address of a go2rtc path that Frigate's web server passes through.
    func socketURL(_ path: String, stream: String) -> String? {
        guard let http = try? url(path, ["src": stream]),
              var parts = URLComponents(url: http, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        return parts.string
    }

    /// The web player needs the login cookie too when Frigate asks for one.
    func shareCookies(with store: WKHTTPCookieStore) async {
        guard let base else { return }
        for cookie in session.configuration.httpCookieStorage?.cookies(for: base) ?? [] {
            await store.setCookie(cookie)
        }
    }
}
