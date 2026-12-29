import SwiftUI
import AVKit

struct DeletePlan: Identifiable {
    let id = UUID()
    let camera: String
    let from: Double     // what is sent to the server
    let to: Double
    let first: Double    // what will actually disappear
    let last: Double
    let count: Int
}

struct RecordingsView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var camera = ""
    @State private var day = Date()
    @State private var hour = Calendar.current.component(.hour, from: Date())
    @State private var segments: [Segment] = []
    @State private var start: Double = 0      // seconds into the hour
    @State private var end: Double = 60
    @State private var player = AVPlayer()
    @State private var plan: DeletePlan?
    @State private var clip: URL?
    @State private var message: String?
    @State private var busy = false

    private var dayInterval: DateInterval {
        Calendar.current.dateInterval(of: .day, for: day) ?? DateInterval(start: day, duration: 86400)
    }
    private var hourStart: Double { dayInterval.start.timeIntervalSince1970 + Double(hour) * 3600 }
    private var from: Double { hourStart + start }
    private var to: Double { hourStart + end }
    private var key: String { "\(camera)|\(hourStart)" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Camera", selection: $camera) {
                        ForEach(client.cameras, id: \.self) { Text($0.pretty).tag($0) }
                    }
                    DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date)
                    Picker("Hour", selection: $hour) {
                        ForEach(0..<Int((dayInterval.duration / 3600).rounded()), id: \.self) { index in
                            Text(dayInterval.start.addingTimeInterval(Double(index) * 3600),
                                 format: .dateTime.hour().minute()).tag(index)
                        }
                    }
                }
                Section {
                    VideoPlayer(player: player).aspectRatio(16 / 9, contentMode: .fit)
                        .listRowInsets(EdgeInsets())
                    TimelineBar(segments: segments, hourStart: hourStart, start: $start, end: $end)
                        .frame(height: 56)
                    fineTune("From", value: $start, range: 0...(end - 1))
                    fineTune("To", value: $end, range: (start + 1)...3600)
                } header: {
                    Text("Drag across the bar to select")
                } footer: {
                    Text(segments.isEmpty ? "No recordings in this hour." : "Blue: recorded. Orange: motion. Red: objects.")
                }
                Section {
                    Button("Play selection", systemImage: "play", action: play)
                    Button("Prepare clip", systemImage: "square.and.arrow.down") { Task { await export() } }
                    if let clip { ShareLink("Save or share clip", item: clip) }
                    if client.isAdmin {
                        Button("Delete selection", systemImage: "trash", role: .destructive) {
                            Task { await preparePlan() }
                        }
                    } else {
                        Text("Deleting needs an admin account.").foregroundStyle(.secondary)
                    }
                }
                .disabled(busy || camera.isEmpty)
                if busy { ProgressView() }
                if let message { Text(message) }
            }
            .navigationTitle("Recordings")
            .onAppear { if camera.isEmpty { camera = client.cameras.first ?? "" } }
            .task(id: key) {
                player.replaceCurrentItem(with: nil)
                segments = []
                clip = nil
                message = nil
                await load()
            }
            .onChange(of: from) { clip = nil }
            .onChange(of: to) { clip = nil }
            .onDisappear { player.pause() }
            .alert("Delete recordings?", isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }),
                   presenting: plan) { plan in
                Button("Delete permanently", role: .destructive) { Task { await delete(plan) } }
                Button("Cancel", role: .cancel) {}
            } message: { plan in
                Text("\(plan.camera.pretty)\n\(stamp(plan.first)) to \(stamp(plan.last))\n\(plan.count) segments. Frigate deletes whole segments, so this can be wider than your selection.\n\nThis cannot be undone. Exports, snapshots, thumbnails and previews are not removed.")
            }
        }
    }

    private func fineTune(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        Stepper(value: value, in: range, step: 1) {
            LabeledContent(title, value: stamp(hourStart + value.wrappedValue))
        }
    }

    private func stamp(_ time: Double) -> String {
        Date(timeIntervalSince1970: time).formatted(.dateTime.day().month().hour().minute().second())
    }

    private func load() async {
        guard !camera.isEmpty else { return }
        do {
            let result = try await client.segments(camera: camera, from: hourStart, to: hourStart + 3600)
            if !Task.isCancelled { segments = result }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private func play() {
        do {
            player.replaceCurrentItem(with: try client.recordingItem(camera: camera, from: from, to: to))
            player.play()
        } catch { message = error.localizedDescription }
    }

    private func export() async {
        busy = true
        defer { busy = false }
        do { clip = try await client.exportClip(camera: camera, from: from, to: to) }
        catch { message = error.localizedDescription }
    }

    /// Asks the server what overlaps the selection, using the same rule as its delete.
    private func preparePlan() async {
        busy = true
        defer { busy = false }
        let (cam, a, b) = (camera, from, min(to, Date().timeIntervalSince1970))
        guard a < b else { message = "That time is in the future."; return }
        do {
            let hit = try await client.segments(camera: cam, from: a, to: b)
            guard let first = hit.map(\.start_time).min(), let last = hit.map(\.end_time).max() else {
                message = "Nothing recorded in that selection."
                return
            }
            plan = DeletePlan(camera: cam, from: a, to: b, first: first, last: last, count: hit.count)
        } catch { message = error.localizedDescription }
    }

    private func delete(_ plan: DeletePlan) async {
        busy = true
        defer { busy = false }
        player.replaceCurrentItem(with: nil)
        clip = nil
        do {
            message = try await client.deleteRecordings(camera: plan.camera, from: plan.from, to: plan.to)
        } catch { message = error.localizedDescription }
        await load()
    }
}

struct TimelineBar: View {
    let segments: [Segment]
    let hourStart: Double
    @Binding var start: Double
    @Binding var end: Double

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.15)))
                for s in segments {
                    let x = (s.start_time - hourStart) / 3600 * size.width
                    let w = max(1, (s.end_time - s.start_time) / 3600 * size.width)
                    let color: Color = (s.objects ?? 0) > 0 ? .red : (s.motion ?? 0) > 0 ? .orange : .blue
                    context.fill(Path(CGRect(x: x, y: 12, width: w, height: size.height - 24)), with: .color(color))
                }
                let selection = CGRect(x: start / 3600 * size.width, y: 0,
                                       width: max(2, (end - start) / 3600 * size.width), height: size.height)
                context.fill(Path(selection), with: .color(.primary.opacity(0.2)))
                context.stroke(Path(selection), with: .color(.primary), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8).onChanged { drag in
                let a = seconds(drag.startLocation.x, width)
                let b = seconds(drag.location.x, width)
                start = min(min(a, b), 3599)
                end = max(max(a, b), start + 1)
            })
        }
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        (min(max(x / max(width, 1), 0), 1) * 3600).rounded()
    }
}
