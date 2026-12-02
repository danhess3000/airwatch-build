import AVFAudio
import Foundation
import SwiftUI

enum AirWatchAppearance: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: Self { self }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct AirWatchSettingsView: View {
    @ObservedObject var model: AirWatchModel
    @AppStorage(AirWatchPreferences.appearanceKey) private var appearance = AirWatchAppearance.system
    @AppStorage(AirWatchPreferences.radarCourseUpKey) private var courseUp = true
    @AppStorage(AirWatchPreferences.keepAwakeKey) private var keepAwake = false
    @AppStorage(AirWatchPreferences.voiceKey) private var voiceIdentifier = ""
    @AppStorage(AirWatchPreferences.chimeKey) private var chime = true
    @AppStorage(AirWatchPreferences.connectionAlertKey) private var connectionAlerts = true
    @AppStorage(AirWatchPreferences.reminderKey) private var reminder = AirWatchPreferences.defaultReminder
    @AppStorage(AirWatchPreferences.closingKey) private var closing = AirWatchPreferences.defaultClosing
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        Form {
            Section("Display") {
                Picker("Radar orientation", selection: $courseUp) {
                    Text("North Up").tag(false)
                    Text("Course Up").tag(true)
                }
                Picker("Appearance", selection: $appearance) {
                    ForEach(AirWatchAppearance.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                Toggle("Keep screen awake", isOn: $keepAwake)
            }
            Section {
                Picker("Regular reminder", selection: $reminder) {
                    ForEach(AirWatchPreferences.reminderOptions, id: \.self) { seconds in
                        Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
                            .tag(seconds)
                    }
                }
                Picker("Closing update", selection: $closing) {
                    ForEach(AirWatchPreferences.closingOptions, id: \.self) { seconds in
                        Text(Duration.seconds(seconds).formatted(.units(allowed: [.seconds], width: .wide)))
                            .tag(seconds)
                    }
                }
            } header: {
                Text("Reminder intervals")
            } footer: {
                Text("A closing update can come sooner once the aircraft is at least half a mile closer than it was at the last alert.")
            }
            Section {
                Picker("Alert voice", selection: $voiceIdentifier) {
                    Text("System default").tag("")
                    ForEach(voices, id: \.identifier) { voice in
                        Text(voiceLabel(voice)).tag(voice.identifier)
                    }
                    if !voiceIdentifier.isEmpty, !voices.contains(where: { $0.identifier == voiceIdentifier }) {
                        Text("Unavailable voice (using default)").tag(voiceIdentifier)
                    }
                }
                Toggle("Five-beep chime", isOn: $chime)
                Toggle("Pi connection announcements", isOn: $connectionAlerts)
                Button("Test spoken alert") { model.testAlert() }
            } header: {
                Text("Spoken alerts")
            } footer: {
                Text("These settings apply while AirWatch is open.")
            }
            Section {
                SecureField("Pi pairing code", text: $model.pairingCode)
                    .textContentType(.password)
                Button("Pair push alerts with Pi") { Task { await model.pair() } }
                Text(model.pushState).font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Push alerts")
            } footer: {
                Text("For audible alerts while locked, enable Sounds for AirWatch and turn Silent Mode off.")
            }
        }
        .navigationTitle("Settings")
        .onAppear {
            voices = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language.hasPrefix("en-") }
                .sorted { voiceLabel($0).localizedStandardCompare(voiceLabel($1)) == .orderedAscending }
        }
    }

    private func voiceLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        let label = "\(voice.name) · \(voice.language)"
        switch voice.quality {
        case .premium: return "\(label) · Premium"
        case .enhanced: return "\(label) · Enhanced"
        default: return label
        }
    }
}
