import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: ScoutStore

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Bridge address", text: $store.bridgeURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .accessibilityLabel("Bridge address")
                        .onChange(of: store.bridgeURL) { _, _ in store.save() }
                    TextField("Bridge key", text: $store.bridgeKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .accessibilityLabel("Bridge key")
                        .onChange(of: store.bridgeKey) { _, _ in store.save() }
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
                    Text("AD Scout 1.4 (build 5)")
                        .accessibilityLabel("AD Scout version 1.4, build 5")
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
        }
    }
}
