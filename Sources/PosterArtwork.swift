import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct PosterArtwork {
    private static let newsAndTalkGenres = "10763,10767"
    // TMDB keywords: game show, gameshow, and quiz show.
    private static let gameShowKeywords = "4325,310294,279883"

    private struct FeedPage: Decodable {
        struct Title: Decodable {
            let id: Int
            let title: String?
            let name: String?
            let first_air_date: String?
            let release_date: String?
            let poster_path: String?
            let overview: String?
        }
        let results: [Title]
        let total_results: Int
    }

    struct FeedSlice {
        let titles: [Media]
        let total: Int
        let page: Int
        let end: Int
    }
    private struct Match: Decodable {
        let id: Int?
        let poster_path: String?
        let vote_average: Double?
        let vote_count: Int?
    }

    private struct MovieImages: Decodable {
        struct Item: Decodable {
            let file_path: String
            let iso_639_1: String?
            let width: Int?
            let height: Int?
            let vote_count: Int?
            var isPortrait: Bool {
                guard let width, let height, width >= 240, height > 0 else { return false }
                return (0.50...0.85).contains(Double(width) / Double(height))
            }
        }
        let posters: [Item]?
        let logos: [Item]?
    }

    private struct MovieDetails: Decodable {
        let id: Int
        let imdb_id: String?
        let vote_average: Double?
        let vote_count: Int?
        let images: MovieImages?
    }

    private struct TVDetails: Decodable {
        struct Named: Decodable { let name: String; let logo_path: String? }
        struct Credits: Decodable { let cast: [Named] }
        struct Ratings: Decodable {
            struct Entry: Decodable { let iso_3166_1: String; let rating: String }
            let results: [Entry]
        }
        let id: Int
        let images: MovieImages?
        let genres: [Named]?
        let credits: Credits?
        let content_ratings: Ratings?
        let networks: [Named]?
        let production_companies: [Named]?

        var brand: Named? {
            let companies = (networks ?? []) + (production_companies ?? [])
            return companies.first { $0.logo_path?.nonEmpty != nil } ?? companies.first
        }

        func identity(studioLogo: String?) -> SeriesIdentity {
            SeriesIdentity(genres: genres?.map(\.name) ?? [], cast: credits?.cast.map(\.name) ?? [],
                           rating: content_ratings?.results.first { $0.iso_3166_1 == "US" }?.rating.nonEmpty,
                           network: brand?.name, studioLogo: studioLogo)
        }
    }

    private struct TVSeason: Decodable {
        struct Entry: Codable { let episode_number: Int; let runtime: Int? }
        let season_number: Int
        let episodes: [Entry]
    }

    private struct EpisodeMatch: Decodable {
        let season_number: Int
        let episode_number: Int
        let still_path: String?
    }

    private struct MatchResponse: Decodable {
        let movie_results: [Match]
        let tv_results: [Match]
        let tv_episode_results: [EpisodeMatch]?
    }

    let store: Store
    private var settings: Settings { store.settings }

    func paths(for media: [Media], onArrival: ((Int, String?) -> Void)? = nil) async -> [String?] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        config.httpMaximumConnectionsPerHost = 6
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return await withTaskGroup(of: (Int, String?).self) { tasks in
            for (index, item) in media.enumerated() {
                tasks.addTask { (index, await poster(item, session: session)) }
            }
            var paths = Array<String?>(repeating: nil, count: media.count)
            for await (index, path) in tasks {
                paths[index] = path
                onArrival?(index, path)
            }
            return paths
        }
    }

    static let cacheRetention: [(String, TimeInterval)] = [
        ("poster-", 604_800), (BrowseMenuArtwork.cachePrefix, 86_400),
        ("episode-still-", 604_800), ("tmdb-match-", 604_800),
        ("tmdb-still-", 604_800), ("tmdb-series-", 604_800),
        ("tmdb-unavailable-", 120), ("movie-hero-", 604_800),
        ("tmdb-feed-page-", 86_400), ("tmdb-feed-imdb-", 86_400),
    ]

    func cachedPoster(for media: Media) -> String? {
        if !settings.tmdbToken.isEmpty, media.hasTitleID {
            guard let path = try? store.cached(String.self, tmdbPosterKey(media), lifetime: 86_400) else { return nil }
            if !path.isEmpty { return cachedPoster(at: settings.tmdbImages.appendingPathComponent(String(path.dropFirst()))) }
        }
        if let source = media.poster, let url = webURL(source), isCatalogImage(url),
           let cached = cachedPoster(at: url) { return cached }
        guard media.hasTitleID,
              media.poster == nil || media.poster?.contains("images.metahub.space") == false,
              settings.catalogBase.host != "127.0.0.1",
              let fallback = URL(string: "https://images.metahub.space/poster/small/\(media.id)/img") else { return nil }
        return cachedPoster(at: fallback)
    }

    private func cachedPoster(at url: URL) -> String? {
        let file = settings.cacheDirectory.appendingPathComponent("poster-\(digest(url.absoluteString)).jpg")
        return FileManager.default.isReadableFile(atPath: file.path) ? file.path : nil
    }

    func browseFeed(_ feed: BrowseFeed, type: MediaType, page requested: Int, pageSize: Int) async throws -> FeedSlice {
        guard feed != .trending, feed.supports(type), !settings.tmdbToken.isEmpty else {
            throw PoppedError("Set a TMDB key in Alfred to browse this list.")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.httpMaximumConnectionsPerHost = 6
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let remoteSize = 20
        let filters = type == .series ? seriesFeedFilters(feed) : []
        let first = try await feedPage(feed, type: type, filters: filters, page: 1, session: session)
        let total = max(0, min(first.total_results, 500 * remoteSize))
        let page = min(max(0, requested), (max(1, total) - 1) / pageSize)
        let start = page * pageSize
        let end = min(start + pageSize, total)
        let remotePage = start / remoteSize + 1
        var candidates = remotePage == 1 ? first.results
            : try await feedPage(feed, type: type, filters: filters, page: remotePage, session: session).results
        if end > remotePage * remoteSize {
            candidates += try await feedPage(feed, type: type, filters: filters, page: remotePage + 1, session: session).results
        }
        let visible = Array(candidates.dropFirst(start % remoteSize).prefix(end - start))
        let titles = await withTaskGroup(of: (Int, Media?).self) { tasks in
            for (index, title) in visible.enumerated() {
                tasks.addTask { (index, await feedTitle(title, type: type, session: session)) }
            }
            var mapped = Array<Media?>(repeating: nil, count: visible.count)
            for await (index, media) in tasks { mapped[index] = media }
            return mapped.compactMap { $0 }
        }
        return FeedSlice(titles: titles, total: total, page: page, end: end)
    }

    private func feedPage(_ feed: BrowseFeed, type: MediaType, filters: [URLQueryItem],
                          page: Int, session: URLSession) async throws -> FeedPage {
        let path = type == .movie ? ["movie", feed.rawValue] : ["discover", "tv"]
        let query = [URLQueryItem(name: "language", value: "en-US"),
                     URLQueryItem(name: "page", value: String(page))] + filters
        let identity = [settings.tmdbAPI.absoluteString] + path + query.map { "\($0.name)=\($0.value ?? "")" }
        let key = "tmdb-feed-page-" + digest(identity.joined(separator: "|"))
        if let cached = try? store.cached(FeedPage.self, key, lifetime: 900) { return cached }
        guard let data = await tmdbData(path, query: query, session: session),
              let result = try? JSONDecoder().decode(FeedPage.self, from: data) else {
            throw PoppedError("TMDB couldn’t load this list. Try again in a moment.")
        }
        try? store.cache(data, key)
        return result
    }

    private func seriesFeedFilters(_ feed: BrowseFeed) -> [URLQueryItem] {
        // Match TMDB's TV list ordering and date filters, then apply exclusions before paging.
        var filters = [
            URLQueryItem(name: "without_genres", value: Self.newsAndTalkGenres),
            URLQueryItem(name: "without_keywords", value: Self.gameShowKeywords),
            URLQueryItem(name: "include_adult", value: "false"),
            URLQueryItem(name: "sort_by", value: feed == .topRated ? "vote_average.desc" : "popularity.desc"),
        ]
        if feed == .topRated {
            filters.append(URLQueryItem(name: "vote_count.gte", value: "200"))
        }
        if feed == .airingToday || feed == .onTheAir {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let format = DateFormatter()
            format.calendar = calendar
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = calendar.timeZone
            format.dateFormat = "yyyy-MM-dd"
            let today = calendar.startOfDay(for: Date())
            let lastDay = calendar.date(byAdding: .day, value: feed == .onTheAir ? 6 : 0, to: today) ?? today
            filters += [URLQueryItem(name: "timezone", value: calendar.timeZone.identifier),
                        URLQueryItem(name: "air_date.gte", value: format.string(from: today)),
                        URLQueryItem(name: "air_date.lte", value: format.string(from: lastDay))]
        }
        return filters
    }

    private func feedTitle(_ entry: FeedPage.Title, type: MediaType, session: URLSession) async -> Media? {
        guard entry.id > 0, let title = (type == .movie ? entry.title : entry.name)?.nonEmpty else { return nil }
        let endpoint = type == .movie ? "movie" : "tv"
        struct ExternalIDs: Decodable { let id: Int; let imdb_id: String? }
        let key = "tmdb-feed-imdb-" + digest(settings.tmdbAPI.absoluteString + "|\(endpoint)|\(entry.id)")
        let external: ExternalIDs?
        if let cached = try? store.cached(ExternalIDs.self, key, lifetime: 86_400) {
            external = cached
        } else if let data = await tmdbData([endpoint, String(entry.id), "external_ids"], query: [], session: session),
                  let result = try? JSONDecoder().decode(ExternalIDs.self, from: data), result.id == entry.id {
            external = result
            try? store.cache(data, key)
        } else {
            return nil
        }
        guard let imdb = external?.imdb_id,
              imdb.range(of: #"^tt[0-9]+$"#, options: .regularExpression) != nil else { return nil }
        let path = entry.poster_path.flatMap { validTMDBImagePath($0) ? $0 : nil }
        if let path, let data = try? JSONEncoder().encode(path) {
            try? store.cache(data, "tmdb-match-" + digest(settings.tmdbAPI.absoluteString + type.rawValue + imdb))
        }
        let poster = path.map { settings.tmdbImages.appendingPathComponent(String($0.dropFirst())).absoluteString }
        let year = (type == .movie ? entry.release_date : entry.first_air_date).flatMap { String($0.prefix(4)).nonEmpty }
        return Media(feedID: imdb, tmdbID: entry.id, type: type, name: title, release: year, poster: poster, overview: entry.overview)
    }

    private func titleHeroKey(_ media: Media) -> String {
        let source = settings.tmdbToken.isEmpty ? "catalog-logo-only" : "tmdb"
        let variant = media.type == .series ? "series-portrait-v5" : "textless-portrait-v6"
        let identity = [variant, settings.tmdbAPI.absoluteString, settings.catalogBase.absoluteString, source, media.id]
        return "movie-hero-\(digest(identity.joined(separator: "|")))"
    }

    func cachedTitleHero(_ media: Media) -> MovieHero? {
        guard let saved = try? store.cached(MovieHero.self, titleHeroKey(media), lifetime: 86_400),
              saved.poster != nil || (media.type == .series && saved.series != nil),
              [saved.poster, saved.logo, saved.series?.studioLogo].compactMap({ $0 })
                  .allSatisfy(FileManager.default.isReadableFile(atPath:)) else { return nil }
        return saved
    }

    func titleHero(_ media: Media, tmdbID: Int?) async -> MovieHero? {
        if let saved = cachedTitleHero(media) { return saved }
        let key = titleHeroKey(media)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let seriesDetails = media.type == .series ? await seriesDetails(media, session: session) : nil
        let (images, rating) = if let seriesDetails {
            (seriesDetails.images, nil as Double?)
        } else {
            await titleImages(media, tmdbID: tmdbID, session: session)
        }
        // TMDB marks language-neutral items with null. Avoid fallback poster endpoints
        // here because their artwork may already have a localized title printed on it.
        let candidates = textlessPaths(images?.posters)
        let logo = images?.logos?.first { $0.iso_639_1 == "en" && validTMDBImagePath($0.file_path) }?.file_path
            ?? images?.logos?.first { $0.iso_639_1 == nil && validTMDBImagePath($0.file_path) }?.file_path
        async let title = heroLogo(logo, id: media.id, session: session)
        async let studio = studioLogo(seriesDetails?.brand?.logo_path, key: key, session: session)
        let composed = await textlessPoster(candidates, session: session)
        let wordmark = await title
        let posterPath = composed.flatMap { cacheHeroFile($0.data, key: key + "-poster.png") }
        let normalizedLogo = wordmark.flatMap { MovieHero.normalizeLogo($0, monochrome: media.type == .series) }
        let logoPath = normalizedLogo.flatMap { cacheHeroFile($0.data, key: key + "-logo.png") }
        guard posterPath != nil || logoPath != nil || rating != nil || seriesDetails != nil else { return nil }
        let studioPath = await studio
        let result = MovieHero(poster: posterPath, logo: logoPath, logoAspect: normalizedLogo?.aspect,
                               tmdbRating: rating, color: composed?.color ?? "#1B22246B",
                               series: seriesDetails?.identity(studioLogo: studioPath))
        if result.poster != nil || result.series != nil, let record = try? JSONEncoder().encode(result) {
            try? store.cache(record, key)
        }
        return result
    }

    private func studioLogo(_ path: String?, key: String, session: URLSession) async -> String? {
        guard let path, validTMDBImagePath(path),
              let image = await heroImage(at: heroURL(path, size: "w500"), session: session),
              let logo = MovieHero.normalizeLogo(image, monochrome: true) else { return nil }
        return cacheHeroFile(logo.data, key: key + "-studio.png")
    }

    private func seriesDetails(_ media: Media, session: URLSession) async -> TVDetails? {
        guard let id = await seriesID(media, session: session) else { return nil }
        let query = [URLQueryItem(name: "append_to_response", value: "images,credits,content_ratings"),
                     URLQueryItem(name: "language", value: "en-US"),
                     URLQueryItem(name: "include_image_language", value: "en,null")]
        guard let data = await tmdbData(["tv", String(id)], query: query, session: session),
              let result = try? JSONDecoder().decode(TVDetails.self, from: data), result.id == id else { return nil }
        return result
    }

    private func seriesID(_ media: Media, session: URLSession) async -> Int? {
        guard media.type == .series, media.hasTitleID, !settings.tmdbToken.isEmpty else { return nil }
        let key = "tmdb-series-id-" + digest(settings.tmdbAPI.absoluteString + media.id)
        if let cached = try? store.cached(Int.self, key, lifetime: 86_400) { return cached > 0 ? cached : nil }
        guard let match = await tmdbFind(media.id, source: "imdb_id", session: session) else { return nil }
        let id = match.tv_results.first?.id ?? 0
        if let data = try? JSONEncoder().encode(id) { try? store.cache(data, key) }
        return id > 0 ? id : nil
    }

    func nuvioSeriesID(_ media: Media) async -> Int? {
        guard !settings.tmdbToken.isEmpty else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return await seriesID(media, session: session)
    }

    func episodeRuntime(_ episode: Episode?, in media: Media) async -> Int? {
        guard let episode, !settings.tmdbToken.isEmpty else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let id = await seriesID(media, session: session) else { return nil }
        let key = "tmdb-series-runtime-" + digest(settings.tmdbAPI.absoluteString + "\(id):\(episode.season)")
        let episodes: [TVSeason.Entry]
        if let saved = try? store.cached([TVSeason.Entry].self, key, lifetime: 3600) {
            episodes = saved
        } else {
            let path = ["tv", String(id), "season", String(episode.season)]
            guard let data = await tmdbData(path, query: [], session: session),
                  let season = try? JSONDecoder().decode(TVSeason.self, from: data),
                  season.season_number == episode.season else { return nil }
            episodes = season.episodes
            if let encoded = try? JSONEncoder().encode(episodes) { try? store.cache(encoded, key) }
        }
        return episodes.first { $0.episode_number == episode.number }?.runtime.flatMap { $0 > 0 ? $0 : nil }
    }

    func movieTrailerKey(_ media: Media) async -> String? {
        guard !settings.tmdbToken.isEmpty else { return nil }
        struct Videos: Decodable {
            struct Video: Decodable {
                let site: String
                let type: String
                let key: String
                let official: Bool?
            }
            let results: [Video]
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let id = await tmdbFind(media.id, source: "imdb_id", session: session)?.movie_results.first?.id, id > 0,
              let data = await tmdbData(["movie", String(id), "videos"], query: [], session: session),
              let videos = try? JSONDecoder().decode(Videos.self, from: data) else { return nil }
        let trailers = videos.results.filter {
            $0.site.lowercased() == "youtube" && $0.type.lowercased() == "trailer" && $0.key.isYouTubeVideoID
        }
        return (trailers.first { $0.official == true } ?? trailers.first)?.key
    }

    func episodeFrost(for artwork: MovieHero, rows: [CGRect]) -> [String?] {
        guard let path = artwork.poster else { return [] }
        let keys = rows.map { row in
            "movie-hero-episode-frost-v5-" + digest(path + ":" + NSStringFromRect(row)) + ".png"
        }
        let cached = keys.map { settings.cacheDirectory.appendingPathComponent($0).path }
        if cached.allSatisfy(FileManager.default.isReadableFile(atPath:)) { return cached }
        let data = MovieHero.episodeFrost(at: URL(fileURLWithPath: path), color: artwork.color, rows: rows)
        return zip(keys, data).map { key, image in image.flatMap { cacheHeroFile($0, key: key) } }
    }

    func episodeRailFrost(for artwork: MovieHero, width: Int) -> String? {
        guard let poster = artwork.poster else { return nil }
        let key = "movie-hero-rail-frost-v1-" + digest("\(poster):\(artwork.color):\(width)") + ".png"
        let cached = settings.cacheDirectory.appendingPathComponent(key).path
        if FileManager.default.isReadableFile(atPath: cached) { return cached }

        let fullPoster = CGRect(x: 0, y: 0, width: 1, height: 1)
        let data = MovieHero.episodeFrost(at: URL(fileURLWithPath: poster), color: artwork.color,
                                        rows: [fullPoster], viewportWidth: width)
        guard let image = data.first ?? nil else { return nil }
        return cacheHeroFile(image, key: key)
    }

    private func titleImages(_ media: Media, tmdbID: Int?, session: URLSession) async -> (MovieImages?, Double?) {
        guard !settings.tmdbToken.isEmpty else { return (nil, nil) }
        if media.type == .movie, let id = tmdbID, id > 0 {
            let query = [
                URLQueryItem(name: "append_to_response", value: "images"),
                URLQueryItem(name: "language", value: "en-US"),
                URLQueryItem(name: "include_image_language", value: "en,null"),
            ]
            if let data = await tmdbData(["movie", String(id)], query: query, session: session),
               let details = try? JSONDecoder().decode(MovieDetails.self, from: data),
               details.id == id, details.imdb_id == media.id {
                let rating = (details.vote_count ?? 0) > 0 ? details.vote_average : nil
                return (details.images, rating)
            }
        }

        // Older history entries may have no TMDB ID. A stale ID also falls back to the exact IMDb match.
        guard let matches = await tmdbFind(media.id, source: "imdb_id", session: session) else { return (nil, nil) }
        let match = (media.type == .movie ? matches.movie_results : matches.tv_results).first
        guard let match, let id = match.id, id > 0 else { return (nil, nil) }
        let route = media.type == .movie ? "movie" : "tv"
        let images = await tmdbData([route, String(id), "images"],
                                    query: [URLQueryItem(name: "include_image_language", value: "en,null")],
                                    session: session)
            .flatMap { try? JSONDecoder().decode(MovieImages.self, from: $0) }
        return (images, (match.vote_count ?? 0) > 0 ? match.vote_average : nil)
    }

    private func cacheHeroFile(_ data: Data, key: String) -> String? {
        guard (try? store.cache(data, key)) != nil else { return nil }
        return settings.cacheDirectory.appendingPathComponent(key).path
    }

    private func textlessPaths(_ items: [MovieImages.Item]?) -> [String] {
        let eligible = (items ?? []).filter {
            $0.iso_639_1 == nil && $0.isPortrait && validTMDBImagePath($0.file_path)
        }.sorted {
            let firstVotes = $0.vote_count ?? 0, secondVotes = $1.vote_count ?? 0
            if firstVotes != secondVotes { return firstVotes > secondVotes }
            return ($0.width ?? 0) > ($1.width ?? 0)
        }
        return eligible.prefix(3).map(\.file_path)
    }

    private func textlessPoster(_ paths: [String], session: URLSession) async -> (data: Data, color: String)? {
        for path in paths {
            let url = heroURL(path, size: "w780")
            if let image = await heroImage(at: url, session: session), image.width < image.height,
               let portrait = MovieHero.compose(image) {
                return portrait
            }
        }
        return nil
    }

    private func heroURL(_ path: String, size: String) -> URL {
        settings.tmdbImages.deletingLastPathComponent().appendingPathComponent(size)
            .appendingPathComponent(String(path.dropFirst()))
    }

    private func heroLogo(_ path: String?, id: String, session: URLSession) async -> CGImage? {
        if let path, let image = await heroImage(at: heroURL(path, size: "w500"), session: session) { return image }
        guard settings.catalogBase.host != "127.0.0.1",
              let url = URL(string: "https://images.metahub.space/logo/medium/\(id)/img") else { return nil }
        return await heroImage(at: url, session: session)
    }

    private func heroImage(at url: URL, session: URLSession) async -> CGImage? {
        guard let (data, response) = try? await session.data(from: url),
              let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count <= 8_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1440,
        ] as CFDictionary)
    }

    func episodeStill(_ episode: Episode) async -> String? {
        let catalogURL = episode.thumbnail.flatMap(webURL).flatMap { url in
            let allowed = isCatalogImage(url) || (url.scheme == "https" && url.host == "episodes.metahub.space")
            return allowed && url.user == nil && url.password == nil ? url : nil
        }
        guard catalogURL != nil || (episode.tvdb_id != nil && !settings.tmdbToken.isEmpty) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        if let catalogURL, let local = await download(catalogURL, session: session, landscape: true) {
            return local
        }
        guard let path = await tmdbStill(episode, session: session) else { return nil }
        let images = settings.tmdbImages.deletingLastPathComponent()
        let filename = String(path.dropFirst())
        let original = images.appendingPathComponent("original").appendingPathComponent(filename)
        if let local = await download(original, session: session, landscape: true) { return local }
        let thumbnail = images.appendingPathComponent("w300").appendingPathComponent(filename)
        return await download(thumbnail, session: session, landscape: true)
    }

    private func poster(_ media: Media, session: URLSession) async -> String? {
        if let path = await tmdbPoster(media, session: session) {
            let url = settings.tmdbImages.appendingPathComponent(String(path.dropFirst()))
            if let local = await download(url, session: session) { return local }
        }
        if let source = media.poster, let url = webURL(source), isCatalogImage(url),
           let local = await download(url, session: session) {
            return local
        }
        // Older Recently Watched entries do not contain a poster field.
        guard media.hasTitleID, media.poster == nil || media.poster?.contains("images.metahub.space") == false,
              settings.catalogBase.host != "127.0.0.1",
              let fallback = URL(string: "https://images.metahub.space/poster/small/\(media.id)/img") else { return nil }
        return await download(fallback, session: session)
    }

    private func isCatalogImage(_ url: URL) -> Bool {
        if url.scheme == "https" {
            return url.host == "images.metahub.space"
                || (url.host == "live.metahub.space" && url.path.hasPrefix("/poster/"))
                || (url.host == "image.tmdb.org" && url.path.hasPrefix("/t/p/"))
        }
        return url.scheme == "http" && url.host == "127.0.0.1" && settings.catalogBase.host == url.host
    }

    private func tmdbPosterKey(_ media: Media) -> String {
        "tmdb-match-\(digest(settings.tmdbAPI.absoluteString + media.type.rawValue + media.id))"
    }

    private func tmdbPoster(_ media: Media, session: URLSession) async -> String? {
        guard !settings.tmdbToken.isEmpty, media.hasTitleID else { return nil }
        let key = tmdbPosterKey(media)
        if let cached = try? store.cached(String.self, key, lifetime: 86_400) {
            return cached.nonEmpty
        }
        guard let match = await tmdbFind(media.id, source: "imdb_id", session: session) else { return nil }
        let matches = media.type == .movie ? match.movie_results : match.tv_results
        // An IMDb result from another media category is never substituted.
        let path = matches.compactMap(\.poster_path).first(where: validTMDBImagePath) ?? ""
        if let data = try? JSONEncoder().encode(path) { try? store.cache(data, key) }
        return path.nonEmpty
    }

    private func tmdbStill(_ episode: Episode, session: URLSession) async -> String? {
        guard !settings.tmdbToken.isEmpty, let id = episode.tvdb_id, id > 0 else { return nil }
        let key = "tmdb-still-\(digest(settings.tmdbAPI.absoluteString + episode.id + "/\(id)"))"
        if let cached = try? store.cached(String.self, key, lifetime: 86_400) { return cached.nonEmpty }
        guard let matches = await tmdbFind(String(id), source: "tvdb_id", session: session) else { return nil }
        let path = matches.tv_episode_results?.first {
            $0.season_number == episode.season && $0.episode_number == episode.number
        }?.still_path
        let usable = path.flatMap { validTMDBImagePath($0) ? $0 : nil } ?? ""
        if let data = try? JSONEncoder().encode(usable) { try? store.cache(data, key) }
        return usable.nonEmpty
    }

    private func tmdbFind(_ id: String, source: String, session: URLSession) async -> MatchResponse? {
        await tmdbData(["find", id], query: [URLQueryItem(name: "external_source", value: source)], session: session)
            .flatMap { try? JSONDecoder().decode(MatchResponse.self, from: $0) }
    }

    private func tmdbData(_ path: [String], query: [URLQueryItem], session: URLSession) async -> Data? {
        let credential = settings.tmdbToken
        guard !credential.isEmpty else { return nil }
        // TMDB v3 keys use the query parameter, while read access tokens use a Bearer header.
        let apiKey = credential.range(of: #"^[a-fA-F0-9]{32}$"#, options: .regularExpression) != nil
        let authentication = apiKey ? "api-key" : "bearer"
        let pause = "tmdb-unavailable-\(digest(authentication + ":" + credential))"
        if (try? store.cached(Bool.self, pause, lifetime: 120)) == true { return nil }
        let url = path.reduce(settings.tmdbAPI) { $0.appendingPathComponent($1) }
        guard var address = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let parameters = apiKey ? query + [URLQueryItem(name: "api_key", value: credential)] : query
        address.queryItems = parameters.isEmpty ? nil : parameters
        guard let endpoint = address.url else { return nil }

        var request = URLRequest(url: endpoint)
        if !apiKey { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse else { return nil }
        if [401, 403, 429].contains(response.statusCode) {
            try? store.cache(Data("true".utf8), pause)
        }
        guard response.statusCode == 200 else { return nil }
        return data
    }

    private func validTMDBImagePath(_ path: String) -> Bool {
        path.range(of: #"^/[A-Za-z0-9_-]+\.(jpg|jpeg|png|webp)$"#, options: .regularExpression) != nil
    }

    private func download(_ url: URL, session: URLSession, landscape: Bool = false) async -> String? {
        let prefix = landscape ? "episode-still-v2" : "poster"
        let key = "\(prefix)-\(digest(url.absoluteString)).jpg"
        let file = settings.cacheDirectory.appendingPathComponent(key)
        if FileManager.default.isReadableFile(atPath: file.path) { return file.path }
        guard let (data, response) = try? await session.data(from: url),
              let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count <= 8_000_000,
              let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: landscape ? 1080 : 720,
              ] as CFDictionary),
              landscape ? image.width > image.height : image.height > image.width else { return nil }
        let jpeg = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(output), (try? store.cache(jpeg as Data, key)) != nil else { return nil }
        return file.path
    }
}

private final class ArtworkRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let query = task.originalRequest?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        if task.originalRequest?.value(forHTTPHeaderField: "Authorization") != nil
            || query?.contains(where: { $0.name == "api_key" }) == true {
            // The credential belongs only to the exact API request.
            completionHandler(nil)
        } else if request.url?.scheme == "https",
                  ["images.metahub.space", "episodes.metahub.space", "image.tmdb.org"].contains(request.url?.host ?? "") {
            completionHandler(request)
        } else if let source = response.url, let destination = request.url,
                  source.host == "images.metahub.space",
                  ["/poster/", "/logo/"].contains(where: { source.path.hasPrefix($0) }),
                  destination.scheme == "https", destination.host == "live.metahub.space",
                  destination.path == source.path, destination.user == nil, destination.password == nil {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}
