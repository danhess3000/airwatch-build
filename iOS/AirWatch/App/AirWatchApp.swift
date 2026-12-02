import ActivityKit
import AVFAudio
import AudioToolbox
import CallKit
import SwiftUI
import UserNotifications
import UIKit

private extension Notification.Name {
    static let airWatchDeviceToken = Notification.Name("AirWatchDeviceToken")
}

final class AirWatchPushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            DispatchQueue.main.async { application.registerForRemoteNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        NotificationCenter.default.post(name: .airWatchDeviceToken, object: token)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("APNS REGISTRATION ERROR: \(error)")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Direct polling already voices foreground events; avoid a duplicate chime.
        let isAudioFallback = notification.request.identifier.hasPrefix("airwatch-audio-fallback-")
        completionHandler(isAudioFallback ? [.banner, .list] : [])
    }
}

@main
struct AirWatchApp: App {
    @UIApplicationDelegateAdaptor(AirWatchPushDelegate.self) private var pushDelegate
    @StateObject private var model = AirWatchModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AirWatchPreferences.keepAwakeKey) private var keepScreenAwake = false
    @AppStorage(AirWatchPreferences.appearanceKey) private var appearance = AirWatchAppearance.system

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                AirWatchDashboard(model: model)
                    .navigationTitle("AirWatch")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink {
                                AirWatchSettingsView(model: model)
                            } label: {
                                Image(systemName: "gearshape")
                                    .accessibilityLabel("Settings")
                            }
                        }
                    }
            }
            .preferredColorScheme(appearance.colorScheme)
            .onAppear {
                model.start()
                updateIdleTimer(for: scenePhase)
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .onChange(of: keepScreenAwake) { _, _ in
                updateIdleTimer(for: scenePhase)
            }
            .onChange(of: scenePhase) { _, phase in
                updateIdleTimer(for: phase)
                if phase == .active { model.start() }
                if phase == .background { model.stop() }
            }
        }
    }

    private func updateIdleTimer(for phase: ScenePhase) {
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake && phase == .active
    }
}

private struct AirWatchDashboard: View {
    @ObservedObject var model: AirWatchModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(model.connectionState, systemImage: model.connectionWarning ? "wifi.exclamationmark" : "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.connectionWarning ? Color.orange : Color.primary)
                if let status = model.status {
                    RadarView(status: status, lastCourse: model.lastRadarCourse)
                    receiverHealth(status)
                }
                if model.hasLiveActivity {
                    Button("Dismiss current alert") { model.dismissCurrentAlert() }
                        .buttonStyle(.bordered)
                }
                if !model.events.isEmpty {
                    Text("Recent alerts").font(.headline)
                    ForEach(model.events.reversed()) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.headline).font(.subheadline.bold())
                            if !event.detailLine.isEmpty { Text(event.detailLine).font(.subheadline) }
                            Text(Date(timeIntervalSince1970: event.timestamp), style: .time)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    private func receiverHealth(_ status: AirWatchStatus) -> some View {
        GroupBox("Receiver health") {
            VStack(alignment: .leading, spacing: 8) {
                if status.status != "ok" {
                    Text(status.status).foregroundStyle(.orange)
                }
                ForEach(["gps", "1090", "978"], id: \.self) { name in
                    if let item = status.health?[name] {
                        Label {
                            Text("\(name.uppercased()): \(item.detail)")
                        } icon: {
                            Image(systemName: item.healthy && !item.faulted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.healthy && !item.faulted ? .green : .orange)
                        }
                    }
                }
                Text("1090: \(status.aircraft1090Count ?? 0)  ·  978: \(status.aircraft978Count ?? 0)")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct RadarView: View {
    let status: AirWatchStatus
    let lastCourse: Double?
    @AppStorage(AirWatchPreferences.radarCourseUpKey) private var courseUp = true

    private var targets: [AirWatchTarget] {
        (status.interesting ?? []).filter { target in
            guard let distance = target.distanceMI, let bearing = target.bearing else { return false }
            return distance >= 0 && distance.isFinite && bearing.isFinite
        }.sorted { ($0.distanceMI ?? 0) < ($1.distanceMI ?? 0) }
    }

    private var rotation: Double { courseUp ? lastCourse ?? 0 : 0 }

    private var range: Double {
        max(2, ceil((targets.prefix(12).compactMap(\.distanceMI).max() ?? 0) / 2) * 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Nearby aircraft").font(.headline)
                Spacer()
                Text(courseUp && lastCourse != nil ? "Course Up" : "North Up")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if courseUp && lastCourse == nil {
                Text("Showing north until GPS has a direction of travel")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let radius = min(geometry.size.width, geometry.size.height) * 0.43
                ZStack {
                    ForEach(1...3, id: \.self) { ring in
                        Circle().stroke(.secondary.opacity(0.35), lineWidth: 1)
                            .frame(width: radius * 2 * CGFloat(ring) / 3,
                                   height: radius * 2 * CGFloat(ring) / 3)
                    }
                    Path { path in
                        path.move(to: CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2 - radius))
                        path.addLine(to: CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2 + radius))
                        path.move(to: CGPoint(x: geometry.size.width / 2 - radius, y: geometry.size.height / 2))
                        path.addLine(to: CGPoint(x: geometry.size.width / 2 + radius, y: geometry.size.height / 2))
                    }.stroke(.secondary.opacity(0.25), lineWidth: 1)
                    if let lastCourse {
                        Image(systemName: "location.north.fill")
                            .rotationEffect(.degrees(lastCourse - rotation))
                            .foregroundStyle(.blue)
                    } else {
                        Circle().fill(.blue).frame(width: 8, height: 8)
                    }
                    let north = -rotation * .pi / 180
                    let compassRadius = radius + 8
                    Text("N")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .position(x: geometry.size.width / 2 + CGFloat(sin(north)) * compassRadius,
                                  y: geometry.size.height / 2 - CGFloat(cos(north)) * compassRadius)
                    ForEach(Array(targets.prefix(12))) { target in
                        if let distance = target.distanceMI, let bearing = target.bearing {
                            let angle = (bearing - rotation) * .pi / 180
                            let offset = radius * CGFloat(min(distance / range, 1))
                            Circle()
                                .fill(target.alertable == true ? .red : .cyan)
                                .frame(width: 12, height: 12)
                                .overlay(Circle().stroke(.white, lineWidth: 1))
                                .position(x: geometry.size.width / 2 + CGFloat(sin(angle)) * offset,
                                          y: geometry.size.height / 2 - CGFloat(cos(angle)) * offset)
                                .accessibilityLabel(Text("\(target.label), \(distance.formatted(.number.precision(.fractionLength(1)))) miles"))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 260)
            HStack {
                Text("Center: your GPS position")
                Spacer()
                Text("Outer ring: \(range.formatted()) mi")
            }.font(.caption2).foregroundStyle(.secondary)
            Text("Red: alertable  ·  Blue: other classified aircraft")
                .font(.caption2).foregroundStyle(.secondary)
            if targets.isEmpty {
                Text("No nearby classified aircraft with a current position")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(Array(targets.prefix(3))) { target in
                    HStack {
                        Circle().fill(target.alertable == true ? .red : .cyan)
                            .frame(width: 8, height: 8)
                        Text(target.label).lineLimit(1)
                        Spacer()
                        if let distance = target.distanceMI {
                            Text("\(distance.formatted(.number.precision(.fractionLength(1)))) mi")
                        }
                    }.font(.caption)
                }
            }
            Text("Position updated \(Date(timeIntervalSince1970: status.updated), style: .relative)")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

@MainActor
final class AirWatchModel: ObservableObject {
    @Published var connectionState = "Connecting to the Pi…"
    @Published private(set) var connectionWarning = false
    @Published var status: AirWatchStatus?
    @Published private(set) var lastRadarCourse: Double?
    @Published var events: [AirWatchEvent] = []
    @Published var pairingCode = UserDefaults.standard.string(forKey: "AirWatchPairingCode") ?? ""
    @Published var pushState = "Awaiting Apple push registration"
    @Published var hasLiveActivity = false

    private let base = URL(string: "http://172.20.10.2:8099")!
    private var monitorTask: Task<Void, Never>?
    private var linkHealth = PiLinkHealth()
    private var announcedConnectionLoss = false
    private var cursor: Int?
    private var instanceID: String?
    private var factors: [String: AirWatchEvent] = [:]
    private let voice = VoiceAlerts()
    private var liveActivity: Activity<AirWatchAttributes>?
    private var lastLiveState: AirWatchAttributes.ContentState?
    private var activityRevision = 0
    private var deviceToken: String?
    private var activityToken: String?
    private var tokenObserver: NSObjectProtocol?

    init() {
        liveActivity = Activity<AirWatchAttributes>.activities.first
        hasLiveActivity = liveActivity != nil
        tokenObserver = NotificationCenter.default.addObserver(
            forName: .airWatchDeviceToken, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                self?.deviceToken = note.object as? String
                await self?.sendTokens()
            }
        }
        if let liveActivity { observePushToken(liveActivity) }
    }

    func start() {
        guard monitorTask == nil else { return }
        monitorTask = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        monitorTask?.cancel()
        monitorTask = nil
        linkHealth.pause()
        connectionState = "Pi monitoring paused"
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        var request = URLRequest(url: URL(string: path, relativeTo: base)!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 3
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    private func refresh() async {
        do {
            let newStatus = try await get("/api/status", as: AirWatchStatus.self)
            let batch = try await get("/api/events?since=\(cursor ?? 0)", as: EventBatch.self)
            try Task.checkCancellation()
            let now = Date().timeIntervalSince1970
            guard newStatus.isFresh(at: now) else {
                reportConnectionFailure("Pi data is stale")
                return
            }

            status = newStatus
            if let course = newStatus.liveCourse(at: now) {
                lastRadarCourse = course
            }
            connectionState = "Pi connected"
            connectionWarning = false
            if linkHealth.recordSuccess(), announcedConnectionLoss {
                announcedConnectionLoss = false
                if AirWatchPreferences.enabled(AirWatchPreferences.connectionAlertKey) {
                    voice.speak("AirWatch connection restored.", title: "Pi connected", detail: "Live monitoring has resumed.")
                }
            }

            let reset = cursor == nil || batch.latestEventID < (cursor ?? 0) ||
                (instanceID != nil && batch.instanceID != nil && instanceID != batch.instanceID)
            let transitions = batch.events.filter { reset || $0.eventID > (cursor ?? 0) }
            if reset {
                factors.removeAll()
                events = Array(transitions.suffix(20))
            }
            for event in transitions {
                if let hex = event.hex {
                    if event.eventType == "factor_entered" { factors[hex] = event }
                    if event.eventType == "factor_cleared" { factors.removeValue(forKey: hex) }
                }
            }
            if !reset {
                for event in transitions {
                    print("LATENCY PHONE_EVENT id=\(event.eventID) type=\(event.eventType) pi_ts=\(event.timestamp) phone_ts=\(now)")
                    events.append(event)
                    if event.eventType == "factor_entered", let hex = event.hex,
                       factors[hex]?.eventID != event.eventID { continue }
                    if !event.spokenText.isEmpty, abs(now - event.timestamp) <= 15 {
                        voice.speak(event)
                    }
                    updateLiveActivity(event)
                }
                if events.count > 40 { events.removeFirst(events.count - 40) }
            }
            cursor = batch.latestEventID
            instanceID = batch.instanceID
            remindActiveFactors(from: newStatus, now: now, starting: reset)
            if newStatus.health?["gps"]?.faulted == true {
                updateLiveActivity(headline: "GPS LOST", detail: "Position alerts suspended", fault: true)
            }
        } catch {
            guard !Task.isCancelled else { return }
            reportConnectionFailure("Pi connection unavailable")
        }
    }

    private func reportConnectionFailure(_ message: String) {
        connectionState = message
        connectionWarning = true
        status = nil
        if linkHealth.recordFailure(at: ProcessInfo.processInfo.systemUptime),
           AirWatchPreferences.enabled(AirWatchPreferences.connectionAlertKey) {
            announcedConnectionLoss = true
            voice.speak("AirWatch warning. Pi data unavailable.",
                        title: message, detail: "Live aircraft alerts are paused.")
        }
    }

    private func remindActiveFactors(from status: AirWatchStatus, now: Double, starting: Bool) {
        guard status.status == "ok", status.health?["gps"]?.faulted != true else { return }
        let timing = AirWatchReminderTiming.load()
        for target in status.interesting ?? [] {
            guard target.alertable == true, target.distanceMI != nil,
                  let previous = factors[target.hex] else { continue }
            let reminder = previous.reminder(at: target, timestamp: now)
            if starting {
                factors[target.hex] = reminder
            } else if reminder.shouldRemind(after: previous, timing: timing) {
                factors[target.hex] = reminder
                voice.speak(reminder)
                if hasLiveActivity { updateLiveActivity(reminder) }
            }
        }
    }

    func testAlert() {
        voice.speak(
            "Police Bell four zero seven, N nine one one Z R, your 2 o’clock, 1.2 miles, 900 feet, closing.",
            title: "TEST · Police Bell 407",
            detail: "2 o’clock · 1.2 mi · 900 ft · closing"
        )
        updateLiveActivity(headline: "TEST · Police Bell 407",
                           detail: "2 o’clock · 1.2 mi · 900 ft · closing", fault: false)
    }

    func dismissCurrentAlert() {
        guard hasLiveActivity else { return }
        let activities = Activity<AirWatchAttributes>.activities
        activityRevision += 1
        lastLiveState = nil
        liveActivity = nil
        activityToken = nil
        hasLiveActivity = false
        Task {
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func updateLiveActivity(_ event: AirWatchEvent) {
        updateLiveActivity(headline: event.headline, detail: event.detailLine,
                           fault: event.eventType == "health_fault")
    }

    private func updateLiveActivity(headline: String, detail: String, fault: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = AirWatchAttributes.ContentState(
            headline: headline, detail: detail, fault: fault
        )
        guard state != lastLiveState else { return }
        lastLiveState = state
        let revision = activityRevision
        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(120)
        )
        Task {
            guard revision == activityRevision else { return }
            if let liveActivity {
                await liveActivity.update(content)
            } else {
                liveActivity = try? Activity.request(
                    attributes: AirWatchAttributes(label: "AirWatch"), content: content,
                    pushType: .token
                )
                if let activity = liveActivity {
                    hasLiveActivity = true
                    observePushToken(activity)
                }
            }
        }
    }

    private func observePushToken(_ activity: Activity<AirWatchAttributes>) {
        Task {
            if let token = activity.pushToken {
                guard liveActivity?.id == activity.id else { return }
                activityToken = token.map { String(format: "%02x", $0) }.joined()
                await sendTokens()
            }
            for await token in activity.pushTokenUpdates {
                guard liveActivity?.id == activity.id else { return }
                activityToken = token.map { String(format: "%02x", $0) }.joined()
                await sendTokens()
            }
        }
    }

    func pair() async {
        UserDefaults.standard.set(pairingCode, forKey: "AirWatchPairingCode")
        await sendTokens()
    }

    private func sendTokens() async {
        guard !pairingCode.isEmpty else {
            pushState = "Enter the Pi pairing code after push is configured"
            return
        }
        var payload = [String: String]()
        if let deviceToken { payload["device_token"] = deviceToken }
        if let activityToken { payload["activity_token"] = activityToken }
        guard !payload.isEmpty else {
            pushState = "Waiting for APNs device or Live Activity token"
            return
        }
        do {
            var request = URLRequest(url: URL(string: "/api/register-push", relativeTo: base)!)
            request.httpMethod = "POST"
            request.timeoutInterval = 5
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + pairingCode, forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (_, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            pushState = "Push token paired with Pi"
        } catch {
            pushState = "Push pairing failed: \(error.localizedDescription)"
        }
    }
}

@MainActor
final class VoiceAlerts: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private struct Alert {
        let text: String
        let title: String
        let detail: String
        let aircraft: String?
        let created: Date
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let calls = CXCallObserver()
    private var chime: AVAudioPlayer?
    private var utterance: AVSpeechUtterance?
    private var current: Alert?
    private var pending: [Alert] = []
    private var interruptionObserver: NSObjectProtocol?

    override init() {
        super.init()
        synthesizer.delegate = self
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.presentInterruptedAlerts() }
        }
    }

    deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    }

    func speak(_ event: AirWatchEvent) {
        speak(event.spokenText, title: event.headline, detail: event.detailLine, aircraft: event.hex)
    }

    func speak(_ text: String, title: String, detail: String, aircraft: String? = nil) {
        if let aircraft { pending.removeAll { $0.aircraft == aircraft } }
        pending.append(Alert(text: text, title: title, detail: detail, aircraft: aircraft, created: Date()))
        playNext()
    }

    private func playNext() {
        guard current == nil else { return }
        pending.removeAll { Date().timeIntervalSince($0.created) > 15 }
        guard !pending.isEmpty else { return }
        let session = AVAudioSession.sharedInstance()
        guard !calls.calls.contains(where: { !$0.hasEnded }) else {
            presentInterruptedAlerts()
            return
        }
        do {
            try session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            presentInterruptedAlerts()
            return
        }

        current = pending.removeFirst()
        if AirWatchPreferences.enabled(AirWatchPreferences.chimeKey),
           let url = Bundle.main.url(forResource: "AirWatchFiveBeepAlert", withExtension: "wav") {
            chime = try? AVAudioPlayer(contentsOf: url)
            chime?.delegate = self
        }
        if chime?.play() != true { playSpeech() }
    }

    private func playSpeech() {
        guard let current, utterance == nil else { return }
        chime = nil
        let speech = AVSpeechUtterance(string: current.text)
        if let identifier = UserDefaults.standard.string(forKey: AirWatchPreferences.voiceKey), !identifier.isEmpty {
            speech.voice = AVSpeechSynthesisVoice(identifier: identifier)
        }
        speech.rate = 0.468
        utterance = speech
        synthesizer.speak(speech)
    }

    private func presentInterruptedAlerts() {
        let alerts = [current].compactMap { $0 } + pending
        guard !alerts.isEmpty else { return }
        current = nil
        pending.removeAll()
        chime?.stop()
        chime = nil
        utterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        for alert in alerts where Date().timeIntervalSince(alert.created) <= 15 {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.detail
            let request = UNNotificationRequest(identifier: "airwatch-audio-fallback-\(alert.aircraft ?? UUID().uuidString)",
                                                content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.chime === player { self.playSpeech() } }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in if self.chime === player { self.playSpeech() } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didStart utterance: AVSpeechUtterance) {
        print("LATENCY SPEECH_START phone_ts=\(Date().timeIntervalSince1970) text=\(utterance.speechString)")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.utterance === utterance else { return }
            self.utterance = nil
            self.current = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.playNext()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.utterance === utterance { self.presentInterruptedAlerts() }
        }
    }
}
