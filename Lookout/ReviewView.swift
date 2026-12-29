import SwiftUI
import AVKit

struct ReviewView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @State private var items: [ReviewItem] = []
    @State private var severity = "alert"
    @State private var day = Date()
    @State private var choosingDay = false
    @State private var opened: String?
    @State private var path: [String] = []
    @State private var error: String?

    private var shown: [ReviewItem] {
        items.filter {
            (severity == "all" || $0.severity == severity)
                && (router.reviewCamera == nil || $0.camera == router.reviewCamera)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 12) {
                title
                filters
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if let error { Text(error).foregroundStyle(Theme.danger) }
                        ForEach(shown) { item in
                            EventRow(item: item,
                                     title: item.title,
                                     detail: "\(item.camera.pretty) · \(clock(item.start_time)) · \(item.lengthText)",
                                     selected: opened == item.id,
                                     unread: item.has_been_reviewed != true) {
                                opened = item.id
                                path = [item.id]
                            }
                        }
                        if shown.isEmpty && error == nil {
                            Text("Nothing to review.").font(.footnote).foregroundStyle(Theme.muted).padding()
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
                .refreshable { await load() }
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if let item = items.first(where: { $0.id == id }) { ReviewPlayer(item: item) }
            }
            .task(id: Calendar.current.startOfDay(for: day)) { await load() }
            .sheet(isPresented: $choosingDay) {
                DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding()
                    .presentationDetents([.medium])
                    .onChange(of: day) { choosingDay = false }
            }
        }
    }

    private var title: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Review").font(.system(size: 28, weight: .bold))
                Text(Calendar.current.isDateInToday(day) ? "Last 24 hours" : day.formatted(.dateTime.day().month(.wide)))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button { choosingDay = true } label: {
                Image(systemName: "calendar").foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44).background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Choose day")
        }
        .padding(.horizontal, 16)
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Pill(title: "Alerts", on: severity == "alert", color: Theme.alert) { severity = "alert" }
                Pill(title: "Detections", on: severity == "detection", color: Theme.detection) { severity = "detection" }
                Pill(title: "All", on: severity == "all") { severity = "all" }
                Menu {
                    Button("All cameras") { router.reviewCamera = nil }
                    ForEach(client.cameras, id: \.self) { camera in
                        Button(camera.pretty) { router.reviewCamera = camera }
                    }
                } label: {
                    PillLabel(title: router.reviewCamera?.pretty ?? "All cameras", on: router.reviewCamera != nil)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func load() async {
        let today = Calendar.current.isDateInToday(day)
        let start = Calendar.current.startOfDay(for: day).timeIntervalSince1970
        let now = Date().timeIntervalSince1970
        do {
            let result = try await client.reviews(after: today ? now - 86400 : start,
                                                  before: today ? now : start + 86400)
            if Task.isCancelled { return }
            items = result
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct ReviewPlayer: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @AppStorage("preroll") private var preroll = 2.0
    let item: ReviewItem
    @State private var player = AVPlayer()

    var body: some View {
        VStack(spacing: 16) {
            VideoPlayer(player: player)
            Button("Show in history", systemImage: "film") {
                router.history(camera: item.camera, at: item.start_time - preroll)
            }
            .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("\(item.title) · \(item.camera.pretty)")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let end = item.end_time ?? Date().timeIntervalSince1970
            if let video = try? await client.recordingItem(camera: item.camera, from: item.start_time - preroll, to: end + 5) {
                player.replaceCurrentItem(with: video)
                player.play()
                try? await client.markReviewed(item.id)
            }
        }
        .onDisappear { player.pause() }
    }
}
