FreXplorer - a small Frigate client for iPhone/iPad

Needs: Frigate 0.18 or later, a Mac with Xcode 26 or later, iOS 17+.

1. Open Lookout.xcodeproj.
2. Target Lookout > Signing & Capabilities: choose your team, change the bundle id.
3. Plug in the iPhone, pick it at the top, press Run.

Server: http://IP:5000 (no login, LAN only, never expose it to the internet)
or port 8971 behind a trusted HTTPS certificate with a Frigate login.
Self-signed certificates are not supported.

Live video uses the same connection as Frigate's web page (MSE, then WebRTC),
through the server address above. No go2rtc port is needed.
H.265 recordings labelled 'hev1' are relabelled 'hvc1' on the phone so iPhone can play them.

Test delete first on a short, old range you do not care about.
