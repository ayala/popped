import Foundation

struct StreamPresentation {
    let quality: String
    let languages: [String]
    let filename: String
    let size: String
    let seeders: String

    // Some listings use a Cyrillic р in progressive resolution tags.
    private static let resolution = #"(?i)\b(?:(?:4320|2160|1440|1080|720|576|480|360)[p\u0440]|1080i|8k|4k|uhd)\b"#
    private static let dolbyVision = #"(?i)\b(?:dolby[ ._-]+vision|dovi|dvhe|dv)\b"#
    private static let dynamics = [
        #"(?i)\bhdr[ ._-]*10(?:\+|[ ._-]*plus)(?!\w)"#,
        #"(?i)\bhdr[ ._-]*10\b"#,
        #"(?i)\b(?:hdr|hlg|sdr)\b"#,
    ]
    private static let release = #"(?i)(?<![\p{L}\p{N}])(?:hdtv|web[ ._-]*(?:dl|rip)|telesync|hd[ ._-]*ts|ts(?=[._-]+\w)|(?:hd[ ._-]*)?cam(?:[ ._-]*rip)?)(?![\p{L}\p{N}])"#
    private static let metadataMarkers: Set<Character> = ["👤", "👥", "🧍", "💾", "📦", "⚙", "⚙️"]

    init(_ stream: Stream) {
        let hint = stream.displayText(stream.behaviorHints?.filename, limit: 255)
        let detail = stream.details ?? ""
        let descriptor = [stream.label, hint ?? "", detail].joined(separator: " ")

        let isUHD = Self.match(#"(?i)\b(?:uhd|ultra[ ._-]+hd)\b"#, in: descriptor) != nil
        let resolution = Self.match(Self.resolution, in: descriptor).map { token in
            let normalized = token.lowercased().replacingOccurrences(of: "\u{0440}", with: "p")
            switch normalized {
            case "4320p", "8k": return "8K"
            case "2160p", "4k", "uhd": return "4K"
            default: return normalized
            }
        }
        let vision = Self.match(Self.dolbyVision, in: descriptor).map { _ in "Dolby Vision" }
        let hdr = Self.dynamics.lazy.compactMap { Self.match($0, in: descriptor) }.first.map {
            $0.uppercased().replacingOccurrences(of: "PLUS", with: "+")
                .filter { $0.isLetter || $0.isNumber || $0 == "+" }
        }
        let release = Self.match(Self.release, in: descriptor).map { token in
            switch token.lowercased().filter(\.isLetter) {
            case "hdtv": return "HDTV"
            case "webdl": return "WEB-DL"
            case "webrip": return "WEBRip"
            case "telesync", "hdts", "ts": return "Telesync"
            default: return "CAM"
            }
        }
        let tags: [(String, String)] = [
            (#"(?i)\bblu[ ._-]?ray\b"#, "Blu-ray"),
            (#"(?i)(?<![\p{L}\p{N}])dvd(?:[ ._-]*(?:rip|remux|video|iso|r))?(?![\p{L}\p{N}])"#, "DVD"),
            (#"(?i)\bbd[ ._-]?rip\b"#, "BDRip"),
            (#"(?i)\bremux\b"#, "Remux"),
            (#"(?i)\btrue[ ._-]?hd\b"#, "Dolby TrueHD"),
            (#"(?i)\batmos\b"#, "Dolby Atmos"),
            (#"(?i)\bimax[ ._-]+enhanced\b"#, "IMAX Enhanced"),
            (#"(?i)\bthx\b"#, "THX"),
        ]
        let dtsX = Self.match(#"(?i)\bdts[: ._-]+x\b"#, in: descriptor) != nil
        let dts = dtsX ? "DTS:X" : Self.match(#"(?i)\bdts\b"#, in: descriptor).map { _ in "DTS" }
        let tagged = tags.compactMap { pattern, label in Self.match(pattern, in: descriptor).map { _ in label } }
        let formats = [resolution ?? (isUHD ? "4K" : nil), vision, hdr, release, dts].compactMap { $0 } + tagged
        quality = formats.joined(separator: " · ")
        size = [stream.description, stream.title, stream.name].lazy
            .compactMap { stream.displayText($0, limit: nil) }
            .compactMap { Self.capture(#"(?i)(\d+(?:[.,]\d+)?\s*(?:[kmgt]i?b))\b"#, in: $0) }
            .first
            .map { $0.uppercased().replacingOccurrences(of: #"(?<=\d)\s*(?=[KMGT])"#,
                                                       with: " ", options: .regularExpression) } ?? ""
        seeders = Self.capture(#"(?:👤|👥|🧍)\s*(\d[\d,.]*)"#, in: detail) ?? ""
        languages = Self.countryCodes(in: detail)

        let head = detail.prefix { !Self.metadataMarkers.contains($0) && Self.countryCode($0) == nil }
        let fallback = Self.separate(String(head))
        let visibleName = hint.map(Self.separate) ?? fallback
        filename = [stream.providerLabel, visibleName == quality ? nil : visibleName.nonEmpty]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private static func separate(_ value: String) -> String {
        value.replacingOccurrences(of: #"\s*[/|]+\s*"#, with: " · ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func match(_ pattern: String, in value: String) -> String? {
        value.range(of: pattern, options: .regularExpression).map { String(value[$0]) }
    }

    private static func capture(_ pattern: String, in value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let result = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(result.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }

    private static func countryCodes(in value: String) -> [String] {
        var seen = Set<String>()
        return value.compactMap(countryCode).filter { seen.insert($0).inserted }
    }

    private static func countryCode(_ character: Character) -> String? {
        let scalars = character.unicodeScalars
        guard scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) else { return nil }
        return String(String.UnicodeScalarView(scalars.compactMap { Unicode.Scalar($0.value - 0x1F1E6 + 65) }))
    }
}
