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
    /// Set when the camera sends no usable sound; live video then runs without it.
    @Published private(set) var soundUnavailable = false
    /// Shown in Stream details when the app had to correct the camera's picture settings.
    @Published private(set) var note = ""
    let webView: WKWebView
    /// Fill the frame (cropping the edges) instead of showing the whole picture, for grid tiles.
    var fills = false
    private var generation = 0
    private weak var client: FrigateClient?
    private var stream = ""
    private var withSound = false

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        // Reaches a server with its own certificate (port 8971) once the person trusted it.
        webView.navigationDelegate = TrustingNavigation.shared
        webView.configuration.userContentController.add(MessageRelay(self), name: "live")
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = false
    }

    /// Sound is only asked for when not muted: some cameras send an empty sound track,
    /// and asking for it would hold the picture back.
    func start(_ client: FrigateClient, stream: String, muted: Bool) {
        generation += 1
        let mine = generation
        if stream != self.stream { soundUnavailable = false }
        self.client = client
        self.stream = stream
        withSound = !muted && !soundUnavailable
        phase = .connecting
        size = .zero
        reason = ""
        note = ""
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
            webView.loadHTMLString(Self.page(mse: mse, rtc: rtc, muted: muted, sound: withSound, fills: fills), baseURL: base)
        }
    }

    func stop() {
        generation += 1
        webView.loadHTMLString("<html><body style=\"background:#000\"></body></html>", baseURL: nil)
        phase = .connecting
        size = .zero
    }

    func setMuted(_ muted: Bool) {
        if !muted, !withSound, !soundUnavailable, let client {
            start(client, stream: stream, muted: false)   // reconnect with sound
        } else {
            run("setMuted(\(muted))")
        }
    }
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
            note = message["fixed"] as? String ?? ""
        case "noaudio":
            soundUnavailable = true
            withSound = false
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

    private static func page(mse: String, rtc: String, muted: Bool, sound: Bool, fills: Bool) -> String {
        """
        <!doctype html>
        <html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}video{width:100%;height:100%;object-fit:\(fills ? "cover" : "contain");background:#000}</style>
        </head><body>
        <video id="v" playsinline autoplay muted></video>
        <script>
        const MSE_URL = \(literal(mse)), RTC_URL = \(literal(rtc));
        const VIDEO_CODECS = ['avc1.640029','avc1.64002A','avc1.640033','hvc1.1.6.L153.B0'];
        const AUDIO_CODECS = ['mp4a.40.2','mp4a.40.5','flac','opus'];
        let wantAudio = \(sound);
        // MP4-HELPERS-START
        // go2rtc builds the stream header from what the camera announces. Cameras that announce
        // nothing (Aqara, for one) get stand-in picture settings (128x96), and iPhone then shows
        // black. The real settings arrive with every keyframe, so they are copied into the header.
        const U32 = (b, i) => ((b[i] << 24) >>> 0) + (b[i + 1] << 16) + (b[i + 2] << 8) + b[i + 3];
        const T4 = (b, i) => String.fromCharCode(b[i], b[i + 1], b[i + 2], b[i + 3]);
        function W32(b, i, v) { b[i] = (v >>> 24) & 255; b[i + 1] = (v >>> 16) & 255; b[i + 2] = (v >>> 8) & 255; b[i + 3] = v & 255; }
        function W16(b, i, v) { b[i] = (v >>> 8) & 255; b[i + 1] = v & 255; }
        function boxes(b, s, e) {
          const out = []; let p = s;
          while (p + 8 <= e) {
            let size = U32(b, p), h = 8;
            if (size === 1) { size = U32(b, p + 8) * 4294967296 + U32(b, p + 12); h = 16; }
            else if (size === 0) size = e - p;
            if (size < h || p + size > e) break;
            out.push({type: T4(b, p + 4), s: p, e: p + size, h: h});
            p += size;
          }
          return out;
        }
        const SKIP = {stsd: 8, avc1: 78, avc3: 78};
        const INSIDE = ['moov', 'trak', 'mdia', 'minf', 'stbl', 'stsd', 'avc1', 'avc3'];
        function pathTo(b, type, s, e) {
          for (const x of boxes(b, s, e)) {
            if (x.type === type) return [x];
            if (INSIDE.indexOf(x.type) >= 0) {
              const r = pathTo(b, type, x.s + x.h + (SKIP[x.type] || 0), x.e);
              if (r) return [x].concat(r);
            }
          }
          return null;
        }
        function rbsp(n) {
          const out = []; let zeros = 0;
          for (let i = 0; i < n.length; i++) {
            if (zeros >= 2 && n[i] === 3) { zeros = 0; continue; }
            zeros = n[i] === 0 ? zeros + 1 : 0;
            out.push(n[i]);
          }
          return out;
        }
        function bitReader(d) {
          let p = 0;
          const bit = () => { const v = (d[p >> 3] >> (7 - (p & 7))) & 1; p++; return v; };
          const bits = n => { let v = 0; for (let i = 0; i < n; i++) v = v * 2 + bit(); return v; };
          const ue = () => { let z = 0; while (bit() === 0 && z < 32) z++; return Math.pow(2, z) - 1 + bits(z); };
          const se = () => { const k = ue(); return k % 2 ? (k + 1) / 2 : -k / 2; };
          return {bit: bit, bits: bits, ue: ue, se: se};
        }
        function parseSPS(nal) {
          const r = bitReader(rbsp(nal).slice(1));
          const profile = r.bits(8); r.bits(16); r.ue();
          let chroma = 1, sep = 0, bdl = 8, bdc = 8;
          if ([100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].indexOf(profile) >= 0) {
            chroma = r.ue();
            if (chroma === 3) sep = r.bit();
            bdl = r.ue() + 8; bdc = r.ue() + 8; r.bit();
            if (r.bit()) {
              for (let i = 0; i < (chroma === 3 ? 12 : 8); i++) {
                if (!r.bit()) continue;
                let last = 8, nextScale = 8;
                for (let j = 0; j < (i < 6 ? 16 : 64); j++) {
                  if (nextScale !== 0) nextScale = (last + r.se() + 256) % 256;
                  last = nextScale === 0 ? last : nextScale;
                }
              }
            }
          }
          r.ue();
          const poc = r.ue();
          if (poc === 0) r.ue();
          else if (poc === 1) { r.bit(); r.se(); r.se(); const n = r.ue(); for (let i = 0; i < n; i++) r.se(); }
          r.ue(); r.bit();
          const wmb = r.ue() + 1, hmu = r.ue() + 1;
          const frameOnly = r.bit();
          if (!frameOnly) r.bit();
          r.bit();
          let cl = 0, cr = 0, ct = 0, cb = 0;
          if (r.bit()) { cl = r.ue(); cr = r.ue(); ct = r.ue(); cb = r.ue(); }
          const mono = sep || chroma === 0;
          const cx = mono || chroma === 3 ? 1 : 2;
          const cy = (mono || chroma !== 1 ? 1 : 2) * (2 - frameOnly);
          return {profile: profile, chroma: chroma, bdl: bdl, bdc: bdc,
                  width: wmb * 16 - (cl + cr) * cx, height: (2 - frameOnly) * hmu * 16 - (ct + cb) * cy};
        }
        // SPS and PPS sent with a keyframe (H.264, 4-byte lengths), or null
        function inbandPS(b) {
          let sps = null, pps = null;
          for (const x of boxes(b, 0, b.length)) {
            if (x.type !== 'mdat') continue;
            const nals = []; let p = x.s + x.h, ok = true;
            while (p + 4 <= x.e) { const n = U32(b, p); p += 4; if (n <= 0 || p + n > x.e) { ok = false; break; } nals.push(b.subarray(p, p + n)); p += n; }
            if (!ok || p !== x.e) continue;
            for (const n of nals) { const t = n[0] & 31; if (t === 7 && !sps) sps = n; if (t === 8 && !pps) pps = n; }
          }
          return sps && pps ? {sps: sps, pps: pps} : null;
        }
        function buildAvcC(sps, pps, info) {
          const body = [1, sps[1], sps[2], sps[3], 0xff, 0xe1, sps.length >> 8, sps.length & 255];
          for (let i = 0; i < sps.length; i++) body.push(sps[i]);
          body.push(1, pps.length >> 8, pps.length & 255);
          for (let i = 0; i < pps.length; i++) body.push(pps[i]);
          if ([100, 110, 122, 144].indexOf(info.profile) >= 0) body.push(0xfc | (info.chroma & 3), 0xf8 | ((info.bdl - 8) & 7), 0xf8 | ((info.bdc - 8) & 7), 0);
          const box = new Uint8Array(8 + body.length);
          W32(box, 0, box.length); box[4] = 97; box[5] = 118; box[6] = 99; box[7] = 67;
          box.set(body, 8);
          return box;
        }
        // The header with the real settings, or null when it already has them
        function repairInit(init, ps) {
          const path = pathTo(init, 'avcC', 0, init.length);
          if (!path) return null;
          const box = path[path.length - 1];
          const body = init.subarray(box.s + box.h, box.e);
          const cur = (body[5] & 31) ? body.subarray(8, 8 + ((body[6] << 8) | body[7])) : new Uint8Array(0);
          if (cur.length === ps.sps.length && cur.every((v, i) => v === ps.sps[i])) return null;
          const info = parseSPS(ps.sps);
          if (!(info.width > 0 && info.height > 0 && info.width <= 8192 && info.height <= 8192)) return null;
          const fresh = buildAvcC(ps.sps, ps.pps, info);
          const delta = fresh.length - (box.e - box.s);
          const out = new Uint8Array(init.length + delta);
          out.set(init.subarray(0, box.s), 0);
          out.set(fresh, box.s);
          out.set(init.subarray(box.e), box.s + fresh.length);
          for (let i = 0; i < path.length - 1; i++) { const a = path[i]; if (a.h === 8) W32(out, a.s, U32(init, a.s) + delta); }
          for (const a of path) if (a.type === 'avc1' || a.type === 'avc3') { W16(out, a.s + 32, info.width); W16(out, a.s + 34, info.height); }
          const trak = path.find(a => a.type === 'trak');
          if (trak) {
            const tk = boxes(out, trak.s + 8, trak.e + delta).find(a => a.type === 'tkhd');
            if (tk) { const off = tk.s + tk.h + (out[tk.s + tk.h] === 1 ? 88 : 76); W32(out, off, info.width * 65536); W32(out, off + 4, info.height * 65536); }
          }
          const hx = v => (v < 16 ? '0' : '') + v.toString(16).toUpperCase();
          return {init: out, codec: 'avc1.' + hx(ps.sps[1]) + hx(ps.sps[2]) + hx(ps.sps[3]), width: info.width, height: info.height};
        }
        // MP4-HELPERS-END
        const video = document.getElementById('v');
        video.muted = \(muted);
        let ws = null, pc = null, mode = '', codecs = '', fixed = '', reported = false, finished = false, sessionId = 0;
        let attempt = 0, timer = null, userPaused = false;
        const plan = ['mse', 'webrtc'];

        function post(msg) { try { window.webkit.messageHandlers.live.postMessage(msg); } catch (e) {} }

        function report() {
          if (video.videoWidth > 0 && video.videoHeight > 0) {
            reported = true;
            post({type: 'playing', width: video.videoWidth, height: video.videoHeight, mode: mode, codecs: codecs, fixed: fixed});
          }
        }
        video.addEventListener('resize', report);
        video.addEventListener('loadedmetadata', report);
        video.addEventListener('playing', report);
        video.addEventListener('canplay', () => { if (!userPaused) video.play().catch(() => {}); });

        function cleanup() {
          sessionId++;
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
          if (attempt >= plan.length) {
            if (!wantAudio) { finished = true; post({type: 'failed', reason: reason || 'no video'}); return; }
            wantAudio = false; attempt = 0; post({type: 'noaudio'});
          }
          const kind = plan[attempt++];
          let ok = false;
          try { ok = kind === 'mse' ? startMSE() : startRTC(); } catch (e) { reason = String(e); }
          if (!ok) { next(reason || (kind + ' not available')); return; }
          timer = setTimeout(() => {
            if (reported) return;
            if (wantAudio) { wantAudio = false; attempt = 0; post({type: 'noaudio'}); next('no picture with sound'); }
            else next(kind + ' timed out');
          }, wantAudio ? 8000 : 10000);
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
          const mine = sessionId;
          ms.addEventListener('sourceopen', () => {
            if (mine !== sessionId) return;
            const wanted = wantAudio ? VIDEO_CODECS.concat(AUDIO_CODECS) : VIDEO_CODECS;
            const supported = wanted.filter(c => MS.isTypeSupported('video/mp4; codecs="' + c + '"')).join();
            let sb = null, queue = [], held = [], init = null, mime = '', wait = null;
            const pump = () => {
              if (!sb || sb.updating || mine !== sessionId) return;
              try {
                if (queue.length) {
                  let size = 0;
                  for (const q of queue) size += q.byteLength;
                  const data = new Uint8Array(size);
                  let at = 0;
                  for (const q of queue) { data.set(q, at); at += q.byteLength; }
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
            const begin = ps => {
              if (sb || !init || !mime || mine !== sessionId) return;
              clearTimeout(wait);
              let head = init, type = mime;
              if (ps) {
                try {
                  const r = repairInit(init, ps);
                  if (r) { head = r.init; type = mime.replace(/avc1[.][0-9A-Fa-f]{6}/, r.codec); fixed = 'picture settings taken from the video (' + r.width + ' x ' + r.height + ')'; }
                } catch (e) {}
              }
              codecs = type;
              try {
                sb = ms.addSourceBuffer(type);
                sb.mode = 'segments';
                sb.addEventListener('updateend', pump);
              } catch (e) { next('codec ' + type); return; }
              queue = [head].concat(held);
              held = [];
              video.play().catch(() => {});
              pump();
            };
            const take = data => {
              const ps = inbandPS(data);
              held.push(data);
              if (ps) begin(ps);
              else if (held.length > 400) begin(null);
            };
            ws = new WebSocket(MSE_URL);
            ws.binaryType = 'arraybuffer';
            ws.onopen = () => ws.send(JSON.stringify({type: 'mse', value: supported}));
            ws.onmessage = ev => {
              if (mine !== sessionId) return;
              if (typeof ev.data === 'string') {
                let msg;
                try { msg = JSON.parse(ev.data); } catch (e) { return; }
                if (msg.type === 'mse') mime = msg.value;
                else if (msg.type === 'error') next(String(msg.value));
                return;
              }
              const data = new Uint8Array(ev.data);
              if (sb) { queue.push(data); pump(); return; }
              if (!init) {
                const moov = boxes(data, 0, data.length).find(x => x.type === 'moov');
                if (!moov) { held.push(data); return; }
                init = data.subarray(0, moov.e);
                wait = setTimeout(() => begin(null), 3000);
                if (moov.e < data.length) take(data.subarray(moov.e));
                return;
              }
              take(data);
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
            if (wantAudio) pc.addTransceiver('audio', {direction: 'recvonly'});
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
        // Taps go to the SwiftUI view around the video (opening a camera from the grid).
        holder.isUserInteractionEnabled = false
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
    var fill = false

    var body: some View {
        ZStack {
            WebVideoView(webView: live.webView)
            if live.phase != .playing {
                Snapshot(camera: camera, interval: live.phase == .failed ? 0.5 : 2, fill: fill, paused: paused)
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
