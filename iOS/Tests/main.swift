import Foundation

func check(_ condition: Bool, _ message: String) {
    if !condition { fatalError(message) }
}
func wav(seconds: Int = 1, channels: Int = 1, format: Int = 1) -> Data {
    var bytes = [UInt8]()
    func text(_ s: String) { bytes += Array(s.utf8) }
    func number(_ value: Int, _ count: Int) {
        for shift in 0..<count { bytes.append(UInt8((value >> (shift * 8)) & 255)) }
    }
    let count = 22050 * seconds * 2 * channels
    text("RIFF"); number(36 + count, 4); text("WAVE")
    text("fmt "); number(16, 4); number(format, 2); number(channels, 2)
    number(22050, 4); number(22050 * 2 * channels, 4)
    number(2 * channels, 2); number(16, 2)
    text("data"); number(count, 4); bytes += Array(repeating: 0, count: count)
    return Data(bytes)
}
let valid = "http://172.20.10.2:8100/audio/" + String(repeating: "a", count: 32) + ".wav"
check(SpokenAlertAudio.allowedURL(valid) != nil, "expected Pi URL")
for url in [valid + "?token=x", valid + "#fragment", valid.replacingOccurrences(of: "172.20.10.2", with: "example.com"),
            valid.replacingOccurrences(of: "/audio/", with: "/other/"),
            valid.replacingOccurrences(of: ":8100", with: ":8099"),
            "file:///etc/passwd", "http://172.20.10.2:8100/audio/../../apns.env"] {
    check(SpokenAlertAudio.allowedURL(url) == nil, "untrusted URL accepted")
}
check(SpokenAlertAudio.validWAV(wav()), "valid PCM rejected")
check(!SpokenAlertAudio.validWAV(wav(seconds: 26)), "overlong sound accepted")
check(!SpokenAlertAudio.validWAV(wav(channels: 2)), "stereo accepted")
check(!SpokenAlertAudio.validWAV(wav(format: 3)), "non-PCM accepted")
check(!SpokenAlertAudio.validWAV(Data(wav().dropLast())), "truncated sound accepted")
check(!SpokenAlertAudio.validWAV(Data("not audio".utf8)), "garbage accepted")
var malformed = wav()
malformed[16] = 255; malformed[17] = 255; malformed[18] = 255; malformed[19] = 127
check(!SpokenAlertAudio.validWAV(malformed), "oversized chunk accepted")
print("Spoken alert URL and WAV validation tests passed")

let decoder = JSONDecoder()
let entry = try decoder.decode(AirWatchEvent.self, from: Data("""
    {
        "event_id": 7, "event_type": "factor_entered", "timestamp": 100,
        "hex": "a12345", "registration": "N1203AB", "agency": "Sheriff",
        "aircraft_type": "Bell 407", "distance_mi": 2.2, "clock_position": 12
    }
    """.utf8))
check(entry.spokenText.contains("Sheriff Bell four zero seven N one two zero three A B"), "model and identifier should use individual digits")
check(entry.detailLine.contains("2.2 mi"), "display should preserve the numeric distance")
let target = try decoder.decode(AirWatchTarget.self, from: Data("""
    {"hex": "a12345", "distance_mi": 1.5, "clock_position": 1,
     "movement": "closing", "altitude_ft": 800, "alertable": true}
    """.utf8))
let update = entry.reminder(at: target, timestamp: 110)
check(update.spokenText.contains("your 1 o’clock, 1.5 miles, 800 feet, closing"), "reminder must use live position")
check(update.shouldRemind(after: entry), "closing by at least half a mile should be announced early")
check(!entry.reminder(at: target, timestamp: 109).shouldRemind(after: entry), "early updates need a minimum interval")
check(!update.reminder(at: target, timestamp: 229).shouldRemind(after: update), "unchanged target should stay quiet until due")
check(update.reminder(at: target, timestamp: 230).shouldRemind(after: update), "persistent target needs a periodic reminder")
let minorChange = try decoder.decode(AirWatchTarget.self, from: Data("""
    {"hex": "a12345", "distance_mi": 1.02, "clock_position": 6, "movement": "closing"}
    """.utf8))
check(!update.reminder(at: minorChange, timestamp: 120).shouldRemind(after: update),
      "a changed bearing and less than half a mile of closing should stay quiet")
let materiallyCloser = try decoder.decode(AirWatchTarget.self, from: Data("""
    {"hex": "a12345", "distance_mi": 1.0, "clock_position": 1, "movement": "closing"}
    """.utf8))
check(update.reminder(at: materiallyCloser, timestamp: 120).shouldRemind(after: update),
      "exactly half a mile of closing should trigger an early update")
print("AirWatch alert formatting and reminder tests passed")

func radarStatus(speed: Double, track: Double, source: String = "gpsd", gpsHealthy: Bool = true) throws -> AirWatchStatus {
    try decoder.decode(AirWatchStatus.self, from: Data("""
        {"updated": 100, "status": "ok",
         "receiver": {"track": \(track), "speed_mps": \(speed), "source": "\(source)"},
         "health": {"gps": {"healthy": \(gpsHealthy), "faulted": false, "detail": ""}}}
        """.utf8))
}

let liveRadar = try radarStatus(speed: 5, track: 90)
let stoppedRadar = try radarStatus(speed: 0, track: 160)
let cachedRadar = try radarStatus(speed: 5, track: 170, source: "gpsd_cached")
let invalidRadar = try radarStatus(speed: 5, track: -1)
let unhealthyRadar = try radarStatus(speed: 5, track: 180, gpsHealthy: false)
check(liveRadar.liveCourse(at: 102) == 90, "use the moving vehicle's GPS course")
check(liveRadar.liveCourse(at: 111) == nil, "ignore old snapshots")
check(stoppedRadar.liveCourse(at: 102) == nil, "ignore course while stopped")
check(cachedRadar.liveCourse(at: 102) == nil, "ignore cached GPS fixes")
check(invalidRadar.liveCourse(at: 102) == nil, "ignore out-of-range tracks")
check(unhealthyRadar.liveCourse(at: 102) == nil, "ignore unreliable GPS")
print("AirWatch radar course tests passed")

let defaultsSuite = "airwatch-tests-\(UUID().uuidString)"
let testDefaults = UserDefaults(suiteName: defaultsSuite)!
check(AirWatchReminderTiming.load(from: testDefaults).regular == 120, "default reminder is two minutes")
check(AirWatchReminderTiming.load(from: testDefaults).closing == 10, "default closing delay is ten seconds")
testDefaults.set(60, forKey: AirWatchPreferences.reminderKey)
testDefaults.set(15, forKey: AirWatchPreferences.closingKey)
let customTiming = AirWatchReminderTiming.load(from: testDefaults)
check(!update.reminder(at: target, timestamp: 169).shouldRemind(after: update, timing: customTiming),
      "custom regular reminder must wait the full interval")
check(update.reminder(at: target, timestamp: 170).shouldRemind(after: update, timing: customTiming),
      "custom regular reminder must use the saved setting")
check(!update.reminder(at: materiallyCloser, timestamp: 124).shouldRemind(after: update, timing: customTiming),
      "material closing must wait for the user-selected minimum")
check(update.reminder(at: materiallyCloser, timestamp: 125).shouldRemind(after: update, timing: customTiming),
      "material closing should alert as soon as the selected minimum passes")
testDefaults.set(-1, forKey: AirWatchPreferences.reminderKey)
check(AirWatchReminderTiming.load(from: testDefaults).regular == 120, "invalid settings must fall back to the default")
testDefaults.removePersistentDomain(forName: defaultsSuite)

var link = PiLinkHealth()
check(!link.recordFailure(at: 100), "brief request errors should stay quiet")
check(!link.recordFailure(at: 109), "wait for a sustained Pi connection loss")
check(!link.recordSuccess(), "a brief connection hiccup should not announce recovery")
check(!link.recordFailure(at: 111), "a new failure starts a new timer")
link.pause()
check(!link.recordFailure(at: 150), "time in the background does not count as connection loss")
check(link.recordFailure(at: 160), "announce sustained Pi connection loss")
check(!link.recordFailure(at: 180), "announce only once during an outage")
check(link.recordSuccess(), "announce recovery after a sustained outage")
check(!link.recordSuccess(), "announce recovery only once")
print("AirWatch preferences and Pi connection tests passed")
