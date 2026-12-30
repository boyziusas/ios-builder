import Foundation

/// A displayable timeline needs an actual duration. A partially buffered range,
/// the estimate on a catalogue card or the end of a moving live window is not one.
struct TransportTime: Equatable, Sendable {
    let elapsed: Double
    let length: Double?
    var fraction: Double? { length.map { min(elapsed / $0, 1) } }
    var remaining: Double? { length.map { max(0, $0 - elapsed) } }

    init(time: Double, duration: Double, remembered: Double = 0) {
        let total = Self.valid(duration) ?? Self.valid(remembered)
        length = total
        let now = time.isFinite ? max(0, time) : 0
        elapsed = min(now, total ?? 999_999_999)
    }

    private static func valid(_ value: Double) -> Double? {
        value.isFinite && value > 0 && value <= 999_999_999 ? value : nil
    }

    func target(x: Double, width: Double) -> Double? {
        guard let length, x.isFinite, width.isFinite, width > 0 else { return nil }
        return max(0, min(1, x / width)) * length
    }

    static func label(_ value: Double) -> String {
        let n = value.isFinite ? Int(min(max(value, 0), 999_999_999)) : 0
        if n < 3600 { return String(format: "%d:%02d", n / 60, n % 60) }
        return String(format: "%d:%02d:%02d", n / 3600, (n / 60) % 60, n % 60)
    }

    static func savedTime(item: Double, last: Double, seeking: Bool) -> Double {
        let last = last.isFinite ? max(0, last) : 0
        if seeking || !item.isFinite || item <= 0 { return last }
        return item
    }
}
