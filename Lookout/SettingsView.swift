import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var client: FrigateClient
    @AppStorage("preroll") private var preroll = 2.0
    @State private var stats: ServerStats?
    @State private var storage: [String: CameraStorage] = [:]

    private var disk: ServerStats.Service.Disk? { stats?.service?.storage?["/media/frigate/recordings"] }

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    group("SERVER") {
                        NavigationLink { ConnectionView() } label: {
                            row("Connection", "Home address and away address", client.isAdmin ? "Admin" : "Viewer")
                        }
                        .buttonStyle(.plain)
                        row("Frigate \(stats?.service?.version?.components(separatedBy: "-").first ?? "")",
                            uptime, stats == nil ? "" : "Running")
                    }
                    if disk != nil || !storage.isEmpty {
                        group("STORAGE") { meters }
                    }
                    group("APP") {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Appearance").font(.system(size: 15, weight: .semibold))
                                Text("Screen theme").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            AppearancePicker()
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Playback").font(.system(size: 15, weight: .semibold))
                                Text("Reviews start early").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Picker("Seconds", selection: $preroll) {
                                ForEach([0.0, 2.0, 5.0, 10.0], id: \.self) { Text("\(Int($0)) s").tag($0) }
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8).padding(.bottom, 16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                stats = try? await client.stats()
                storage = (try? await client.storage()) ?? [:]
            }
    }

    private var uptime: String {
        guard let seconds = stats?.service?.uptime else { return "Server status" }
        let hours = Int(seconds / 3600)
        return "Up for \(hours / 24) days, \(hours % 24) hours"
    }

    private func size(_ megabytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(megabytes * 1_048_576), countStyle: .binary)
    }

    @ViewBuilder private var meters: some View {
        if let used = disk?.used, let total = disk?.total, total > 0 {
            meter("Recordings", "\(size(used)) of \(size(total))", used / total)
        }
        let sorted = storage.sorted { ($0.value.usage ?? 0) > ($1.value.usage ?? 0) }
        let sum = max(sorted.reduce(0) { $0 + ($1.value.usage ?? 0) }, 1)
        ForEach(sorted, id: \.key) { camera, value in
            meter(camera.pretty, size(value.usage ?? 0), (value.usage ?? 0) / sum)
        }
    }

    private func meter(_ title: String, _ value: String, _ fraction: Double) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(value).foregroundStyle(Theme.muted)
            }
            .font(.system(size: 14))
            GeometryReader { geo in
                Capsule().fill(Theme.key)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Theme.accent).frame(width: geo.size.width * min(max(fraction, 0), 1))
                    }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func row(_ title: String, _ subtitle: String, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Text(value).font(.system(size: 13)).foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct ConnectionView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var busy = false

    var body: some View {
        Form {
            Section("Addresses") {
                TextField("Home, e.g. http://192.168.1.10:5000", text: $client.homeURL)
                TextField("Away (optional)", text: $client.awayURL)
            }
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Section("Login (leave empty for port 5000)") {
                TextField("User", text: $client.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $client.password)
            }
            Section {
                Button(client.isConnected ? "Reconnect" : "Connect") {
                    Task { busy = true; await client.connect(); busy = false }
                }
                .disabled(busy)
                if client.isConnected { Button("Sign out", role: .destructive) { client.disconnect() } }
                if busy { ProgressView() }
                if let error = client.error { Text(error).foregroundStyle(Theme.danger) }
            }
        }
        .navigationTitle("Connection")
    }
}
