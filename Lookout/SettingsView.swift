import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Addresses") {
                    TextField("Home, e.g. http://192.168.1.10:5000", text: $client.homeURL)
                    TextField("Away (optional)", text: $client.awayURL)
                    TextField("go2rtc (optional), port 1984", text: $client.go2rtcURL)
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
                    if let error = client.error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Server")
        }
    }
}
