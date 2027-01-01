import SwiftUI

/// A camera opened from Home (2.65): live in a pop-up with the camera's buttons and its Recent alerts.
/// Tapping an alert plays it in the same pop-up; Back to live returns to the live picture.
struct CameraPopup: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @EnvironmentObject var router: Router
    let camera: String
    let close: () -> Void
    let openPage: () -> Void
    let openSettings: () -> Void

    /// The camera's alerts of the last 24 hours, newest first.
    @State private var alerts: [ReviewItem] = []
    /// The alert playing instead of the live picture.
    @State private var clip: ReviewItem?
    /// The alerts the arrows step through: the row as it was when the first alert opened.
    @State private var clipList: [ReviewItem] = []

    var body: some View {
        Group {
            if let item = clip, let index = clipList.firstIndex(where: { $0.id == item.id }) {
                ClipPopup(item: item, hasNewer: index > 0, hasOlder: index < clipList.count - 1,
                          close: close,
                          move: { step in
                              let next = index + step
                              if clipList.indices.contains(next) { play(clipList[next]) }
                          },
                          openInHistory: {
                              close()
                              router.history(camera: item.camera, at: item.start_time - 3)
                          },
                          backToLive: { withAnimation(.easeOut(duration: 0.2)) { clip = nil } },
                          footer: AnyView(row))
            } else {
                LiveView(camera: camera, card: LiveCardHooks(close: close, openPage: openPage,
                                                             openSettings: openSettings, footer: AnyView(row)))
            }
        }
        .task(id: socket.reviewTick) {
            while !Task.isCancelled {
                let now = Date().timeIntervalSince1970
                if let result = try? await client.reviews(after: now - 86400, before: now) {
                    alerts = Array(result.filter { $0.isAlert && $0.camera == camera }.prefix(10))
                }
                try? await Task.sleep(for: .seconds(socket.linked ? 60 : 10))
            }
        }
    }

    /// Recent alerts, like the row on Home; hidden when there are none.
    @ViewBuilder private var row: some View {
        if !alerts.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("RECENT ALERTS").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.muted)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(alerts) { item in
                            Button { play(item) } label: {
                                Thumbnail(path: item.thumb_path, width: 96, height: 58)
                                    .overlay(alignment: .bottomLeading) {
                                        Text(clock(item.start_time, seconds: false))
                                            .font(.system(size: 10.5)).foregroundStyle(.white)
                                            .padding(.horizontal, 5).background(.black.opacity(0.75), in: Capsule())
                                            .padding(4)
                                    }
                                    .overlay {
                                        if item.id == clip?.id {
                                            RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.accent, lineWidth: 2.5)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.title) at \(clock(item.start_time, seconds: false))")
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 12)
        }
    }

    /// Plays an alert in the pop-up and marks it seen, as Review does.
    private func play(_ item: ReviewItem) {
        if clip == nil { clipList = alerts }
        withAnimation(.easeOut(duration: 0.2)) { clip = item }
        guard item.has_been_reviewed != true else { return }
        Task {
            try? await client.call("POST", "api/reviews/viewed", ["ids": [item.id], "reviewed": true])
            if let i = alerts.firstIndex(where: { $0.id == item.id }) { alerts[i].has_been_reviewed = true }
            if let i = clipList.firstIndex(where: { $0.id == item.id }) { clipList[i].has_been_reviewed = true }
        }
    }
}
