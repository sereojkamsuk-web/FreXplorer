import SwiftUI
import UIKit

// MARK: Requests used by several screens

extension FrigateClient {
    /// Sends a picture as a form file, as Frigate's face library expects.
    @discardableResult
    func upload(_ path: String, data: Data, filename: String, mime: String) async throws -> JSON {
        let mark = UUID().uuidString
        var body = Data()
        body.append(Data("--\(mark)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mime)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(mark)--\r\n".utf8))
        var request = URLRequest(url: try url(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        request.setValue("multipart/form-data; boundary=\(mark)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return (try? JSON(parsing: try await send(request))) ?? .null
    }

    /// POSTs JSON and hands back the answer one line at a time (used by Chat).
    func streamLines(_ path: String, _ body: [String: Any]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    var request = URLRequest(url: try self.url(path))
                    request.httpMethod = "POST"
                    request.timeoutInterval = 300
                    request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await self.session.bytes(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if code >= 400 {
                        var text = ""
                        for try await line in bytes.lines { text += line }
                        let message = JSON.parse(text)?["message"].string ?? "Server error \(code)."
                        throw FrigateError(message: message)
                    }
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if !line.trimmingCharacters(in: .whitespaces).isEmpty { continuation.yield(line) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Changes part of the configuration at once, without a restart.
    func setConfig(camera: String, topic: String, _ tree: [String: Any]) async throws {
        try await call("PUT", "api/config/set", [
            "requires_restart": 0,
            "update_topic": "config/cameras/\(camera)/\(topic)",
            "config_data": ["cameras": [camera: tree]]
        ])
        await reloadConfig()
    }

    /// Path of a media file on the server, from the full path Frigate reports.
    func mediaPath(_ full: String) -> String {
        var path = full
        if path.hasPrefix("/media/frigate") { path.removeFirst("/media/frigate".count) }
        while path.hasPrefix("/") { path.removeFirst() }
        return path
    }

    /// Width / height of the picture Frigate analyses for a camera.
    func detectRatio(_ camera: String) -> CGFloat {
        let w = config["cameras"][camera]["detect"]["width"].double ?? 16
        let h = config["cameras"][camera]["detect"]["height"].double ?? 9
        return CGFloat(w / max(h, 1))
    }

    /// Who is signed in ("anonymous" when sign-in is switched off).
    var signedInUser: String { username.isEmpty ? "admin" : username }
}

/// "2026-12-29" in the phone's time zone, as Frigate's day summaries use.
func isoDay(_ date: Date) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: date)
}

/// "29 Dec 14:05:09".
func moment(_ time: Double) -> String {
    Date(timeIntervalSince1970: time).formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
}

// MARK: Pictures

/// A camera picture that refreshes, with Frigate's drawing options such as bbox=1 or motion=1.
struct LivePicture: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    var query: [String: String] = [:]
    var interval: Double = 1
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: camera + query.description) {
            while !Task.isCancelled {
                var q = query
                q["h"] = "720"
                if let data = try? await client.data("api/\(camera)/latest.jpg", q), let picture = UIImage(data: data) {
                    image = picture
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }
}

// MARK: Small messages

/// A short message at the bottom of the screen that goes away by itself.
struct NoticeModifier: ViewModifier {
    @Binding var text: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let text {
                Text(text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.selected, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.6)))
                    .padding(.horizontal, 24).padding(.bottom, 24)
                    .transition(.opacity)
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(3))
                        withAnimation { self.text = nil }
                    }
            }
        }
    }
}

extension View {
    func notice(_ text: Binding<String?>) -> some View { modifier(NoticeModifier(text: text)) }
}

/// Asks for one line of text, such as a name.
struct TextRequest: Identifiable {
    let id = UUID()
    let title: String
    var message = ""
    var placeholder = "Name"
    var value = ""
    var button = "Save"
    var secure = false
    let done: (String) -> Void
}

struct TextRequestModifier: ViewModifier {
    @Binding var request: TextRequest?
    @State private var value = ""

    func body(content: Content) -> some View {
        content.alert(request?.title ?? "", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } })) {
            if request?.secure == true {
                SecureField(request?.placeholder ?? "", text: $value)
            } else {
                TextField(request?.placeholder ?? "", text: $value)
            }
            Button(request?.button ?? "Save") {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                let done = request?.done
                request = nil
                if !text.isEmpty { done?(text) }
            }
            Button("Cancel", role: .cancel) { request = nil }
        } message: {
            Text(request?.message ?? "")
        }
        .onChange(of: request?.id) { value = request?.value ?? "" }
    }
}

/// Asks before something that can't be undone.
struct Confirmation: Identifiable {
    let id = UUID()
    let title: String
    var message = ""
    var button = "Delete"
    var destructive = true
    let done: () -> Void
}

struct ConfirmationModifier: ViewModifier {
    @Binding var request: Confirmation?

    func body(content: Content) -> some View {
        content.alert(request?.title ?? "", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } })) {
            Button(request?.button ?? "OK", role: request?.destructive == false ? nil : .destructive) {
                let done = request?.done
                request = nil
                done?()
            }
            Button("Cancel", role: .cancel) { request = nil }
        } message: {
            Text(request?.message ?? "")
        }
    }
}

extension View {
    func textRequest(_ request: Binding<TextRequest?>) -> some View { modifier(TextRequestModifier(request: request)) }
    func confirmation(_ request: Binding<Confirmation?>) -> some View { modifier(ConfirmationModifier(request: request)) }
}

/// Shown when a page has nothing in it, or a server feature is off.
struct EmptyState: View {
    let symbol: String
    let title: String
    var note = ""

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accent)
            Text(title).font(.system(size: 17, weight: .bold)).multilineTextAlignment(.center)
            if !note.isEmpty {
                Text(note).font(.system(size: 13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40).padding(.horizontal, 24)
    }
}

/// A small labelled button used in cards.
struct SmallButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = Theme.text
    var fill: Color = Theme.key
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(fill, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

/// Two columns of text, as in the details of an event.
struct InfoRow: View {
    let name: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(name).font(.system(size: 13)).foregroundStyle(Theme.muted).frame(width: 96, alignment: .leading)
            Text(value).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: Calendar with marked days

/// The system calendar, with a dot under days that have something (recordings, alerts).
struct MarkedCalendar: UIViewRepresentable {
    @Binding var date: Date
    var marked: Set<String>

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        view.calendar = Calendar.current
        view.locale = Locale.current
        view.tintColor = UIColor(Theme.accent)
        view.availableDateRange = DateInterval(start: Date(timeIntervalSince1970: 0), end: Date())
        view.delegate = context.coordinator
        let selection = UICalendarSelectionSingleDate(delegate: context.coordinator)
        selection.selectedDate = Calendar.current.dateComponents([.year, .month, .day], from: date)
        view.selectionBehavior = selection
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UICalendarView, context: Context) {
        let before = context.coordinator.parent.marked
        context.coordinator.parent = self
        if before != marked {
            let calendar = Calendar.current
            let days: [DateComponents] = marked.compactMap { key in
                let parts = key.split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3 else { return nil }
                var c = DateComponents()
                c.calendar = calendar
                c.year = parts[0]; c.month = parts[1]; c.day = parts[2]
                return c
            }
            view.reloadDecorations(forDateComponents: days, animated: false)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
        var parent: MarkedCalendar

        init(_ parent: MarkedCalendar) { self.parent = parent }

        func calendarView(_ calendarView: UICalendarView, decorationFor dateComponents: DateComponents) -> UICalendarView.Decoration? {
            guard let date = Calendar.current.date(from: dateComponents) else { return nil }
            return parent.marked.contains(isoDay(date)) ? .default(color: UIColor(Theme.accent), size: .small) : nil
        }

        func dateSelection(_ selection: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
            guard let dateComponents, let date = Calendar.current.date(from: dateComponents) else { return }
            parent.date = date
        }
    }
}

/// Pick a day; days with something on them have a dot.
struct DayPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @Binding var day: Date
    var marked: Set<String> = []
    var note = ""
    @State private var picked = Date()

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                MarkedCalendar(date: $picked, marked: marked)
                if !note.isEmpty { Note(note).padding(.horizontal, 16) }
                Spacer(minLength: 0)
            }
            .background(Theme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Show") { day = picked; dismiss() } }
            }
            .onAppear { picked = day }
        }
        .presentationDetents([.large])
    }
}

// MARK: Compact top bar

/// Title on the left and our own buttons on the right, in the system bar so taps work on iOS 26,
/// without the system's large-title row or its glass around each item.
struct CompactTopBar<Leading: View, Trailing: View>: ViewModifier {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) { leading() }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) { trailing() }.sharedBackgroundVisibility(.hidden)
            }
        } else {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) { leading() }
                ToolbarItem(placement: .topBarTrailing) { trailing() }
            }
        }
    }
}

/// Liquid Glass capsule on iOS 26, the app's card colour before.
struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.line))
        }
    }
}
