import Foundation

enum MediaType: String, Codable, CaseIterable {
    case movie, series

    var label: String { self == .movie ? "Movie" : "Series" }
}

enum BrowseFeed: String, Codable {
    case trending
    case nowPlaying = "now_playing"
    case popular
    case topRated = "top_rated"
    case upcoming
    case airingToday = "airing_today"
    case onTheAir = "on_the_air"

    func supports(_ type: MediaType) -> Bool {
        switch self {
        case .nowPlaying, .upcoming: return type == .movie
        case .airingToday, .onTheAir: return type == .series
        default: return true
        }
    }

    func heading(for type: MediaType) -> String {
        let titles = type == .movie ? "Movies" : "Series"
        switch self {
        case .trending: return "Trending \(titles)"
        case .nowPlaying: return "Now Playing"
        case .popular: return "Popular \(titles)"
        case .topRated: return "Top Rated \(titles)"
        case .upcoming: return "Upcoming Movies"
        case .airingToday: return "Airing Today"
        case .onTheAir: return "On the Air"
        }
    }
}

struct Media: Codable {
    let id: String
    let name: String
    let type: MediaType
    let releaseInfo: String?
    let poster: String?
    let description: String?
    let genres: [String]?
    let runtime: String?
    let tmdbID: Int?
    let imdbRating: Double?

    private enum CodingKeys: String, CodingKey {
        case id, name, type, releaseInfo, poster, description, genres, runtime, imdbRating
        case tmdbID = "moviedb_id"
    }

    init(feedID: String, tmdbID: Int, type: MediaType, name: String, release: String?, poster: String?, overview: String?) {
        id = feedID
        self.name = name
        self.type = type
        releaseInfo = release
        self.poster = poster
        description = overview
        genres = nil
        runtime = nil
        self.tmdbID = tmdbID
        imdbRating = nil
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        type = try values.decode(MediaType.self, forKey: .type)
        releaseInfo = try values.decodeIfPresent(String.self, forKey: .releaseInfo)
        poster = try values.decodeIfPresent(String.self, forKey: .poster)
        description = try values.decodeIfPresent(String.self, forKey: .description)
        genres = try values.decodeIfPresent([String].self, forKey: .genres)
        runtime = try values.decodeIfPresent(String.self, forKey: .runtime)
        let metadata = try CinemetaMovieMetadata(from: decoder)
        tmdbID = metadata.tmdbID
        imdbRating = metadata.imdbRating
    }

    var displayRelease: String? {
        guard let date = releaseInfo?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty else { return nil }
        if type == .series, date.range(of: #"^[0-9]{4}\s*[-–—−](?:\s*present)?$"#,
                                        options: [.regularExpression, .caseInsensitive]) != nil {
            return String(date.prefix(4))
        }
        return date
    }

    var displayName: String { displayRelease.map { "\(name) (\($0))" } ?? name }
    var hasTitleID: Bool { id.range(of: #"^tt[0-9]+$"#, options: .regularExpression) != nil }
}

struct CinemetaMovieMetadata: Decodable {
    let tmdbID: Int?
    let imdbRating: Double?

    private enum CodingKeys: String, CodingKey {
        case tmdbID = "moviedb_id"
        case imdbRating
    }
}

extension CinemetaMovieMetadata {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = (try? values.decode(Int.self, forKey: .tmdbID))
            ?? (try? values.decode(String.self, forKey: .tmdbID)).flatMap(Int.init)
        tmdbID = id.flatMap { $0 > 0 ? $0 : nil }
        let rating = (try? values.decode(Double.self, forKey: .imdbRating))
            ?? (try? values.decode(String.self, forKey: .imdbRating)).flatMap(Double.init)
        imdbRating = rating.flatMap { (0.1...10).contains($0) ? $0 : nil }
    }
}

struct Episode: Codable {
    let id: String
    let name: String
    let season: Int
    let number: Int
    let released: String?
    let firstAired: String?
    let thumbnail: String?
    let tvdb_id: Int?
    let overview: String?
    let description: String?

    var isRegular: Bool { season > 0 }
    var code: String { String(format: "S%02dE%02d", season, number) }
    var title: String { "\(code) · \(name)" }
}

struct Catalog: Decodable { let metas: [Media] }
struct SeriesDetails: Decodable {
    struct Metadata: Decodable {
        let videos: [Episode]?
        let genres: [String]?
        let cast: [String]?
        let tmdbID: Int?

        private enum CodingKeys: String, CodingKey {
            case videos, genres, cast
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            videos = try values.decodeIfPresent([Episode].self, forKey: .videos)
            genres = try values.decodeIfPresent([String].self, forKey: .genres)
            cast = try values.decodeIfPresent([String].self, forKey: .cast)
            tmdbID = try CinemetaMovieMetadata(from: decoder).tmdbID
        }
    }
    let meta: Metadata
}

struct AddonManifest: Decodable { let id: String }
struct StreamResponse: Decodable { let streams: [Stream] }
struct Stream: Decodable {
    struct BehaviorHints: Decodable {
        let filename: String?

        struct Headers: Decodable {
            let request: [String: String]?
            let response: [String: String]?
        }
        let proxyHeaders: Headers?
    }

    let name: String?
    let title: String?
    let description: String?
    let url: String?
    let behaviorHints: BehaviorHints?
    let headers: [String: String]?
    private var provider: String? = nil

    private enum CodingKeys: String, CodingKey {
        case name, title, description, url, behaviorHints, headers
    }

    func from(_ provider: String, playbackURL: String? = nil) -> Stream {
        var stream = Stream(name: name?.nonEmpty ?? provider, title: title, description: description,
                            url: playbackURL ?? url,
                            behaviorHints: behaviorHints, headers: headers)
        stream.provider = provider
        return stream
    }

    var providerLabel: String? { displayText(provider, limit: 85) }

    var directURL: URL? {
        guard headers?.isEmpty != false,
              behaviorHints?.proxyHeaders?.request?.isEmpty != false,
              behaviorHints?.proxyHeaders?.response?.isEmpty != false,
              let url else { return nil }
        return webURL(url)
    }

    // Add-on labels can contain the same link or credentials as the URL field.
    var label: String {
        [name, title, description].lazy.compactMap { displayText($0) }.first ?? "Direct stream"
    }

    var details: String? {
        [description, title].lazy.compactMap { displayText($0) }.first { $0 != label }
    }

    func displayText(_ value: String?, limit: Int? = 200) -> String? {
        guard let value else { return nil }
        let redacted = value.replacingOccurrences(
            of: #"(?i)(?:[a-z][a-z0-9+.-]*://|www\.)\S+"#,
            with: "", options: .regularExpression
        )
        let normalized = redacted.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (limit.map { String(normalized.prefix($0)) } ?? normalized).nonEmpty
    }
}

enum Page: Codable {
    case trending(MediaType)
    case recent
    case series(Media, String)
    case season(Media, Int, EpisodeFilter, String)
    case streams(Media, Episode?, String)
    case clearHistory

    var label: String {
        switch self {
        case .trending(let type): type == .movie ? "Trending Movies" : "Trending Series"
        case .recent: "Recently Watched"
        case .series(let media, _): "\(media.displayName) › Seasons"
        case .season(let media, let season, let filter, _):
            "\(media.displayName) › \(seasonTitle(season))" + (filter == .all ? "" : " › \(filter.label)")
        case .streams(let media, let episode, _):
            [media.displayName, episode?.code, "Streams"].compactMap { $0 }.joined(separator: " › ")
        case .clearHistory: "Clear History"
        }
    }
}

enum EpisodeFilter: String, Codable, CaseIterable {
    case all, unwatched, watched

    var label: String { rawValue.capitalized }
}

enum Selection: Codable {
    case page(Page)
    case query(String)
    case play(UUID, Int, Bool)
    case copy(UUID, Int)
    case mark(Episode, Bool, String)
    case markSeason(Media, Int, String)
    case removeRecent(String)
    case clearRecent
    case clearWatched
}

struct FilterItem: Encodable {
    struct Modifier: Encodable {
        let subtitle: String
        let arg: String
    }

    let title: String
    let subtitle: String?
    let arg: String?
    let valid: Bool
    let mods: [String: Modifier]?
    let source: StreamPresentation?
    let sourceKey: String?

    private enum CodingKeys: String, CodingKey { case title, subtitle, arg, valid, mods }

    init(_ title: String, _ subtitle: String? = nil, _ selection: Selection? = nil,
         modifiers: [String: (String, Selection)] = [:], source: StreamPresentation? = nil,
         sourceKey: String? = nil) {
        self.title = title
        self.source = source
        self.sourceKey = sourceKey
        self.subtitle = subtitle
        arg = selection.map(payload)
        valid = selection != nil
        mods = modifiers.isEmpty ? nil : modifiers.mapValues {
            Modifier(subtitle: $0.0, arg: payload($0.1))
        }
    }
}

struct FilterOutput: Encodable { let items: [FilterItem] }

struct ActionOutput: Encodable {
    struct Workflow: Encodable {
        let arg: String
        let variables: [String: String]
    }
    let alfredworkflow: Workflow

    init(query: String) {
        alfredworkflow = Workflow(arg: query, variables: ["popped_route": "browse"])
    }

    init(message: String) {
        alfredworkflow = Workflow(arg: message, variables: ["popped_route": "notice"])
    }

    static let done = ActionOutput(message: "")
}

struct PoppedError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func payload(_ selection: Selection) -> String {
    String(decoding: try! JSONEncoder().encode(selection), as: UTF8.self)
}

func seasonTitle(_ season: Int) -> String {
    season == 0 ? "Specials" : "Season \(season)"
}

func webURL(_ value: String) -> URL? {
    guard let components = URLComponents(string: value),
          let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
          let host = components.host, !host.isEmpty,
          components.user == nil, components.password == nil else { return nil }
    return components.url
}

func downloadSourceKey(media: Media, episode: Episode?, url: URL) -> String {
    digest([media.type.rawValue, media.id, episode?.id ?? "", url.absoluteString].joined(separator: "\n"))
}
