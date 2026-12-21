import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var isTesting = false
    @State private var testResult: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Saved on submit or when leaving the
                    // screen (C7) — not on every keystroke.
                    TextField("Bridge address", text: $store.bridgeURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .accessibilityLabel("Bridge address")
                        .onSubmit { store.save() }
                    TextField("Bridge key", text: $store.bridgeKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .accessibilityLabel("Bridge key")
                        .onSubmit { store.save() }
                    Button {
                        Task { await testConnection() }
                    } label: {
                        if isTesting {
                            HStack {
                                ProgressView()
                                Text("Testing…")
                            }
                        } else {
                            Text("Test connection")
                        }
                    }
                    .disabled(isTesting)
                    .accessibilityLabel("Test the bridge connection")
                    if let testResult = testResult {
                        Text(testResult)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(testResult)
                    }
                } header: {
                    Text("PC bridge")
                } footer: {
                    Text("AD Scout asks your PC bridge about each title. The PC needs to be on and reachable at this address.")
                }

                Section {
                    Toggle("Check watchlist in background", isOn: $store.backgroundChecks)
                        .accessibilityLabel("Check watchlist in background")
                        .onChange(of: store.backgroundChecks) { _, isOn in
                            store.save()
                            if isOn {
                                BackgroundCheck.requestNotificationPermission()
                                BackgroundCheck.schedule()
                            } else {
                                BackgroundCheck.cancel()
                            }
                        }
                } header: {
                    Text("Alerts")
                } footer: {
                    Text("Best effort, like Margins: iOS decides when background checks run, so news can arrive a while after it happens. There's no push server — the app checks when iOS lets it, and when you open it.")
                }

                Section {
                    ForEach(ServiceCatalog.all, id: \.self) { service in
                        Toggle(service, isOn: Binding(
                            get: { store.hasService(service) },
                            set: { store.setService(service, on: $0) }
                        ))
                        .accessibilityLabel("I have \(service)")
                    }
                } header: {
                    Text("My services")
                } footer: {
                    Text("Pick the streaming services you have. Title pages then put your services first in Best way to watch, ahead of free services, Audio Vault, and your Stremio.")
                }

                Section {
                    Picker("Region", selection: $store.region) {
                        ForEach(ScoutRegion.all) { region in
                            Text(region.name).tag(region.code)
                        }
                    }
                    .accessibilityLabel("Region for availability lists")
                    .onChange(of: store.region) { _, _ in store.save() }
                } header: {
                    Text("Region")
                } footer: {
                    Text("Title pages list where a title can be watched in this region, from TMDB. That list doesn't confirm audio description there — the audio description verdict always comes from the US listings.")
                }

                Section {
                    Text("AD Scout 2.2.2 (build 16)")
                        .accessibilityLabel("AD Scout version 2.2.2, build 16")
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .onDisappear { store.save() }
        }
    }

    /// Pings the bridge's /health route with whatever is
    /// currently typed (saved first), and reports the
    /// result on screen and by announcement (C7).
    private func testConnection() async {
        store.save()
        isTesting = true
        let ok = await store.client.ping()
        let result = ok
            ? "Connected — the bridge answered."
            : "Couldn't reach the bridge. Check the address and key, and that the PC is on."
        testResult = result
        Announce.post(result)
        isTesting = false
    }
}
