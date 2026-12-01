import Foundation

#if os(iOS)
import ActivityKit

struct AirWatchAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var headline: String
        var detail: String
        var fault: Bool
    }
    var label: String
}

#endif

struct EventBatch: Decodable {
    let events: [AirWatchEvent]
    let latestEventID: Int
    let instanceID: String?

    enum CodingKeys: String, CodingKey {
        case events
        case latestEventID = "latest_event_id"
        case instanceID = "instance_id"
    }
}

struct AirWatchEvent: Decodable, Identifiable {
    let eventID: Int
    let eventType: String
    let timestamp: Double
    let hex: String?
    let flight: String?
    let registration: String?
    let agency: String?
    let airframeClass: String?
    let aircraftType: String?
    let level: String?
    let distanceMI: Double?
    let direction: String?
    let altitudeFT: Double?
    let clockPosition: Int?
    let movement: String?
    let behavior: [String]?
    let component: String?
    let detail: String?

    var id: Int { eventID }
    var identity: String {
        [registration, flight, hex?.uppercased()]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.first ?? "aircraft"
    }
    private static let digitNames = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]

    private var aircraftModel: String {
        let type = aircraftType?.trimmingCharacters(in: .whitespacesAndNewlines)
        return type.flatMap { $0.isEmpty ? nil : $0 }
            ?? (airframeClass == "helicopter" ? "Helicopter" : "Aircraft")
    }
    var aircraftLabel: String {
        [agency, aircraftModel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    private static func digitName(_ character: Character) -> String? {
        guard let digit = character.wholeNumberValue, digitNames.indices.contains(digit) else { return nil }
        return digitNames[digit]
    }
    private var spokenAircraft: String {
        let model = aircraftModel.flatMap { character -> String in
            if let digit = Self.digitName(character) { return " " + digit + " " }
            return String(character)
        }
        let label = [agency, String(model)].compactMap { $0 }.joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard identity != "aircraft" else { return label }
        let identifier = identity.compactMap { character in
            Self.digitName(character) ?? (character.isLetter ? String(character).uppercased() : nil)
        }.joined(separator: " ")
        return identifier.isEmpty ? label : label + " " + identifier
    }
    var headline: String {
        switch eventType {
        case "factor_reminder": return "ACTIVE · \(aircraftLabel) \(identity)"
        case "factor_entered": return "FACTOR · \(aircraftLabel) \(identity)"
        case "factor_cleared": return "CLEAR · \(identity)"
        case "health_fault": return "FAULT · \(component?.uppercased() ?? "SYSTEM")"
        case "health_recovered": return "RESTORED · \(component?.uppercased() ?? "SYSTEM")"
        default: return eventType
        }
    }
    var detailLine: String {
        if eventType.hasPrefix("health_") { return detail ?? "" }
        var parts = [String]()
        if let clockPosition { parts.append("\(clockPosition) o’clock") }
        else if let direction, !direction.isEmpty { parts.append(direction) }
        if let distanceMI { parts.append(String(format: "%.1f mi", distanceMI)) }
        if let altitudeFT { parts.append("\(Int(altitudeFT.rounded())) ft") }
        if let movement, !movement.isEmpty { parts.append(movement) }
        return parts.joined(separator: " · ")
    }
    var spokenText: String {
        switch eventType {
        case "factor_cleared": return "\(spokenAircraft) is no longer a factor."
        case "factor_entered", "factor_reminder":
            let prefix = eventType == "factor_reminder" ? "Still active. " : ""
            var result = prefix + spokenAircraft
            if let clockPosition { result += ", your \(clockPosition) o’clock" }
            else if let direction, !direction.isEmpty { result += ", \(direction)" }
            if let distanceMI { result += String(format: ", %.1f miles", distanceMI) }
            if let altitudeFT { result += ", \(Int((altitudeFT / 100).rounded() * 100)) feet" }
            if movement == "closing" || movement == "moving away", let movement { result += ", \(movement)" }
            return result + "."
        case "health_fault":
            switch component {
            case "gps": return "AirWatch warning. GPS lost. Position is unreliable."
            case "1090": return "AirWatch warning. 1090 receiver offline."
            case "978": return "AirWatch warning. 978 receiver offline."
            default: return "AirWatch warning. \(component ?? "System") fault."
            }
        case "health_recovered": return "AirWatch \(component ?? "system") restored."
        default: return ""
        }
    }
    func reminder(at target: AirWatchTarget, timestamp: Double) -> AirWatchEvent {
        AirWatchEvent(
            eventID: eventID, eventType: "factor_reminder", timestamp: timestamp,
            hex: target.hex, flight: target.flight ?? flight, registration: target.registration ?? registration,
            agency: target.agency ?? agency, airframeClass: target.airframeClass ?? airframeClass,
            aircraftType: target.aircraftType.flatMap { $0.isEmpty ? nil : $0 } ?? aircraftType,
            level: level, distanceMI: target.distanceMI, direction: target.direction,
            altitudeFT: target.altitudeFT, clockPosition: target.clockPosition, movement: target.movement,
            behavior: nil, component: nil, detail: nil
        )
    }

    func shouldRemind(after previous: AirWatchEvent) -> Bool {
        let elapsed = timestamp - previous.timestamp
        if elapsed >= 120 { return true }
        guard elapsed >= 10, movement == "closing",
              let old = previous.distanceMI, let new = distanceMI else { return false }
        return ((old - new) * 100).rounded() >= 50
    }

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id", eventType = "event_type", timestamp, hex, flight
        case registration, agency, component, detail, direction, movement, behavior, level
        case airframeClass = "airframe_class", aircraftType = "aircraft_type"
        case distanceMI = "distance_mi", altitudeFT = "altitude_ft"
        case clockPosition = "clock_position"
    }
}

struct AirWatchStatus: Decodable {
    let updated: Double
    let status: String
    let aircraft1090Count: Int?
    let aircraft978Count: Int?
    let health: [String: HealthComponent]?
    let receiver: AirWatchReceiver?
    let interesting: [AirWatchTarget]?

    func liveCourse(at now: Double) -> Double? {
        guard status == "ok", abs(now - updated) <= 10,
              health?["gps"]?.healthy != false, health?["gps"]?.faulted != true else { return nil }
        return receiver?.reliableCourse
    }

    enum CodingKeys: String, CodingKey {
        case updated, status, health, receiver, interesting
        case aircraft1090Count = "aircraft_1090_count"
        case aircraft978Count = "aircraft_978_count"
    }
}

struct AirWatchReceiver: Decodable {
    let track: Double?
    let speedMPS: Double?
    let source: String?

    var reliableCourse: Double? {
        guard source == nil || source == "gpsd", let track,
              (0...360).contains(track), let speedMPS,
              speedMPS.isFinite, speedMPS >= 2.5 else { return nil }
        return track.truncatingRemainder(dividingBy: 360)
    }

    enum CodingKeys: String, CodingKey {
        case track, source
        case speedMPS = "speed_mps"
    }
}

struct AirWatchTarget: Decodable, Identifiable {
    let hex: String
    let registration: String?
    let flight: String?
    let agency: String?
    let distanceMI: Double?
    let bearing: Double?
    let altitudeFT: Double?
    let alertable: Bool?
    let airframeClass: String?
    let aircraftType: String?
    let direction: String?
    let clockPosition: Int?
    let movement: String?

    var id: String { hex }
    var label: String {
        [registration, flight, hex.uppercased()]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.first ?? "Aircraft"
    }

    enum CodingKeys: String, CodingKey {
        case hex, registration, flight, agency, bearing, alertable, direction, movement
        case airframeClass = "airframe_class", aircraftType = "aircraft_type"
        case clockPosition = "clock_position"
        case distanceMI = "distance_mi"
        case altitudeFT = "altitude_ft"
    }
}

struct HealthComponent: Decodable {
    let healthy: Bool
    let faulted: Bool
    let detail: String
}
