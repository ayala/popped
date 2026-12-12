import AppKit
import AudioToolbox
import CoreText
import Foundation

struct PosterBrowser {
    private static let synopsisLineLimit = 5

    private struct Card: Codable {
        let media: Media
        var artwork: String?
        let resume: Episode?
        let fromHistory: Bool?
    }

    private struct LaunchPosters: Codable {
        let token: Data
        var cards: [Card]
        var revision = 0
        var finished = false
    }

    private struct Request: Encodable {
        let scope: String
        let fields: [String]
        var feed: BrowseFeed? = nil
    }

    private struct DownloadProgress: Codable {
        let sourceUID: String
        let sourceKey: String?
        let started: Date
        var received: Int64 = 0
        var expected: Int64 = 0
        var result: String? = nil

        var percent: Int? {
            guard expected > 0 else { return nil }
            return Int(min(0.99, Double(received) / Double(expected)) * 100)
        }
    }

    let workflow: Workflow
    private var client: Client { workflow.client }
    private var store: Store { workflow.store }
    private let zoomKey = "ui-browser-zoom"

    func run(_ args: [String]) async -> [String: Any] {
        var args = args[...]
        let command = args.popFirst() ?? ""
        if command == "init" { return initialize(args.first ?? "") }
        guard let session = args.popFirst().flatMap(UUID.init(uuidString:)) else { return [:] }
        let sessionKey = "browser-\(session.uuidString)"
        let artworkKey = sessionKey + "-title-artwork"
        let previewKey = sessionKey + "-preview"
        let filesKey = sessionKey + "-files"

        switch command {
        case "launch-maintenance":
            pruneLaunchCache()
            return [:]
        case "launch-poster-fetch":
            await fetchLaunchPosters(sessionKey: sessionKey)
            return [:]
        case "launch-poster-progress":
            return launchPosterProgress(sessionKey: sessionKey, revision: Int(args.first ?? "") ?? 0)
        case "selection-sound":
            await playSelectionSound()
            return [:]
        case "list-selection-sound":
            guard let selected = args.first?.nonEmpty,
                  let previous = args.dropFirst().first?.nonEmpty, selected != previous else { return [:] }
            await playSelectionSound(episode: true)
            return [:]
        case "movie-artwork":
            let fields = Array(args)
            guard let card = decode(Card.self, fields.first),
                  card.media.hasTitleID, let token = requestToken(Request(scope: "title", fields: fields)),
                  pending(artworkKey, token) else { return [:] }
            let isSeries = card.media.type == .series
            if isSeries,
               (try? store.cached(MovieHero.self, episodeRailArtworkKey(sessionKey, media: card.media),
                                  lifetime: 86_400))?.poster != nil { return [:] }
            async let metadata = client.movieMetadata(card.media)
            async let seriesMetadata = isSeries ? try? client.series(card.media) : nil
            let tmdbID: Int?
            if let knownID = card.media.tmdbID {
                tmdbID = knownID
            } else {
                tmdbID = await metadata.tmdbID
            }
            let artworkStore = PosterArtwork(store: store)
            let artwork = await artworkStore.titleHero(card.media, tmdbID: tmdbID)
            let imdbRating = await metadata.imdbRating
            let seriesCatalog = await seriesMetadata
            guard pending(artworkKey, token) else { return [:] }
            var changes = movieArtwork(artwork, title: card.media.name, series: isSeries)
            if isSeries {
                changes.merge(seriesPreviewIdentity(card.media, artwork: artwork, catalog: seriesCatalog)) { _, new in new }
                if let artwork, let record = try? JSONEncoder().encode(artwork) {
                    try? store.cache(record, episodeRailArtworkKey(sessionKey, media: card.media))
                    let zoom = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000))
                        ?? BrowserZoom.index(fields.dropFirst(3).first ?? "1")
                    changes["episodes"] = episodeFrostRefresh(sessionKey: sessionKey, media: card.media,
                                                               layout: .layout(at: zoom))
                    if let rail = liveEpisodeRail(sessionKey: sessionKey, media: card.media,
                                                  layout: .layout(at: zoom), selected: nil) {
                        changes["liveEpisodeRail"] = rail
                    }
                }
                return update(changes)
            }
            changes.merge(movieRatings(tmdb: artwork?.tmdbRating, imdb: imdbRating)) { _, new in new }
            let zoom = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000))
                ?? BrowserZoom.index(fields.dropFirst(3).first ?? "1")
            let layout = BrowserZoom.layout(at: BrowserZoom.index(String(zoom)))
            let aspect = artwork?.logoAspect
            var logo = changes["movieLogo"] as? UI ?? [:]
            logo["constraints"] = logoConstraints(in: layout, aspect: aspect)
            changes["movieLogo"] = logo
            var variables: UI = ["movieLogoAspect": aspect.map { String($0) } ?? ""]
            guard let accent = artwork?.sourceHighlight else { return update(changes, variables: variables) }
            variables["sourceAccent"] = accent
            let rows = (try? store.cached([[String: String]].self, sourceRowsKey(sessionKey, media: card.media),
                                          lifetime: 86_400)) ?? []
            if !rows.isEmpty {
                let active = activeDownloads(trackedDownloads())
                let srcmap = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, UI)? in
                    guard let uid = row["uid"] else { return nil }
                    var fields = nativeSourceRow(row, download: active[row["sourceKey"] ?? uid] ?? active[uid])
                    fields["streamAccent.background"] = accent
                    return (uid, fields)
                })
                changes["streams"] = [
                    "select": "{var:activeSourceUID}",
                    "data": ["type": "basic", "modify": ["replace": ["autoselect": false, "srcmap": srcmap]]],
                ]
            }
            return update(changes, variables: variables)
        case "back", "back-to-search":
            let path = Array(args.dropFirst(2))
            if path.last == "true" && path.count == 3 { return seriesFocus("season") }
            if path.first == "series" && path.dropFirst().first == "streams" {
                try? store.cache(Data(), filesKey)
                return backToEpisode(sessionKey: sessionKey)
            }
            for key in [sessionKey, artworkKey, previewKey, filesKey, sessionKey + "-episode-page"] {
                try? store.cache(Data(), key)
            }
            var fields: UI = ["browser": ["hidden": false], "detail": ["hidden": true]]
            let index = gridFocusIndex(Array(args.prefix(2)))
            let focusPosters = index != nil && command == "back"
            fields.merge(browserFocusFields(focusPosters ? "posters" : "search", index: index)) { _, new in new }
            return update(fields, variables: browserFocusVariables(posters: focusPosters))
        case "grid-focus":
            let index = gridFocusIndex(Array(args))
            return browserFocus(index == nil ? "search" : "posters", index: index)
        case "browser-focus":
            guard let target = args.first, target == "search" || target == "category" else { return [:] }
            let select = args.last != "editing"
            return browserFocus(target, index: args.dropFirst().first.flatMap(Int.init), takeFocus: select)
        case "category-open", "movie-feed-open":
            return openBrowsePicker(command, fields: Array(args), sessionKey: sessionKey)
        case "search-right":
            guard let text = args.first, SearchCaret.moveRight(in: text) else { return [:] }
            return browserFocus("category", index: args.dropFirst().first.flatMap(Int.init))
        case "series-focus":
            guard args.count == 2, args.last == "series", let target = args.first,
                  ["season", "episodes"].contains(target) else { return [:] }
            return seriesFocus(target, sessionKey: sessionKey)
        case "episode-rail-begin", "episode-rail-load":
            let values = Array(args)
            let isBegin = command == "episode-rail-begin"
            guard values.count == (isBegin ? 8 : 4), let url = URL(string: values[0]), url.isFileURL,
                  url.deletingLastPathComponent().resolvingSymlinksInPath().path == store.settings.cacheDirectory.resolvingSymlinksInPath().path,
                  let card = decode(Card.self, values[1]), card.media.type == .series,
                  let currentPage = try? store.cached(String.self, sessionKey + "-episode-page", lifetime: 86_400),
                  url.lastPathComponent == currentPage, let fragment = url.fragment else { return [:] }
            let action = fragment.split(separator: "/")
            guard action.count == 3, let index = Int(action[1]),
                  let rows = try? store.cached([[String: String]].self, episodeRowsKey(sessionKey, media: card.media),
                                               lifetime: 86_400),
                  rows.indices.contains(index), let entry = rows[index]["entry"],
                  let episode = decode(Episode.self, entry), episode.season == Int(values[3]) else { return [:] }
            let phase = isBegin ? "begin" : "load"
            switch action[0] {
            case "select":
                let payload = phase == "begin" ? [values[1], entry, values[2]] : [values[1], entry]
                return await run([phase, session.uuidString, "episode"] + payload)
            case "open-sources":
                return await run([phase, session.uuidString, "open-streams", values[1], entry])
            case "mark", "mark-season":
                guard phase == "begin" else { return [:] }
                return await markEpisode([entry, values[1], values[3]], sessionKey: sessionKey,
                                         wholeSeason: action[0] == "mark-season")
            case "focus-season":
                return isBegin ? seriesFocus("season") : [:]
            case "ready":
                if isBegin {
                    guard let page = try? JSONEncoder().encode(currentPage),
                          (try? store.cache(page, sessionKey + "-episode-page-ready")) != nil else { return [:] }
                    var rail: UI = ["opacity": 1]
                    var fields: UI = ["seriesNavigation": ["hidden": true]]
                    if values[7] == "true" {
                        rail["focus"] = true
                        fields.merge(revealSeriesDetail) { _, new in new }
                    }
                    fields["liveEpisodeRail"] = rail
                    return update(fields, variables: ["seriesOpening": "false"], relayout: false)
                }
                let initialPreviewKey = previewKey + "-initial"
                guard let token = requestToken(Request(scope: "episode", fields: [values[1], entry])),
                      pending(initialPreviewKey, token) else { return [:] }
                try? store.cache(Data(), initialPreviewKey)
                return await run(["load", session.uuidString, "episode", values[1], entry])
            case "go-back":
                guard isBegin else { return [:] }
                return await run(["back", session.uuidString, values[4], values[5], "series", values[6], "false"])
            default:
                return [:]
            }
        case "episode-up":
            guard args.first == "false" else { return [:] }
            return ["functions": ["ids": ["episodes": "selectup"]]]
        case "season-menu":
            return seasonMenu(Array(args))
        case "zoom-detail":
            let values = Array(args)
            guard (5...12).contains(values.count) else { return [:] }
            let index = BrowserZoom.step(from: values[0], direction: values[1])
            let layout = BrowserZoom.layout(at: index)
            saveZoom(index)
            var fields = interfaceSize(index, layout)
            fields.merge(detailGeometry(series: values[4] == "series", zoom: index, layout: layout,
                                        logoAspect: values.dropFirst(6).first.flatMap(Double.init),
                                        episodeCount: values.dropFirst(9).first.flatMap(Int.init))) { _, new in new }
            if values.count >= 6, let seasons = regularSeasons(values[5]), !seasons.isEmpty {
                fields["seasonMenu"] = seasonMenuFrame(zoom: index, count: seasons.count)
                fields["seasonChoices"] = ["constraints": seasonChoicesFrame(zoom: index)]
                if values.count >= 9 && values[8] == "true" {
                    fields["seasonMenuFrost"] = seasonMenuFrost(still: values[7].nonEmpty, zoom: index, count: seasons.count)
                    fields["seasonControl"] = seasonControl(series: true, zoom: index, focused: true)
                }
            }
            if values[4] == "series", let still = values.dropFirst(7).first?.nonEmpty {
                var thumbnail = fields["episodeThumb"] as? UI ?? [:]
                thumbnail.merge(episodeThumbnail(still, layout: layout, zoom: index)) { _, new in new }
                fields["episodeThumb"] = thumbnail
            }
            if values[4] == "series", values.count >= 11 {
                let episode = decode(Episode.self, values[10])
                fields.merge(episodeSynopsis(episode, layout: layout)) { _, new in new }
                if let card = decode(Card.self, values.dropFirst(11).first) {
                    fields["episodes"] = episodeFrostRefresh(sessionKey: sessionKey, media: card.media, layout: layout)
                    fields["liveEpisodeRail"] = liveEpisodeRail(sessionKey: sessionKey, media: card.media,
                                                                layout: layout, selected: episode?.id, takeFocus: false)
                    if liveEpisodeRailIsActive(sessionKey) {
                        var navigation = fields["seriesNavigation"] as? UI ?? [:]
                        navigation["hidden"] = true
                        fields["seriesNavigation"] = navigation
                    }
                }
            }
            var output = update(fields, variables: ["zoom": String(index)])
            output["window"] = layout.resize
            if let cards = decode([Card].self, values[2]),
               let grid = try? posterGrid(cards, selected: Int(values[3]) ?? 0, layout: layout, focus: false),
               let pointer = try? posterPointer(cards, layout: layout) {
                output["replace"] = ["ids": ["posters": grid, "posterPointer": pointer]]
            }
            return output
        case "play", "alternate", "copy":
            return await act(args.first ?? "")
        case "movie-trailer":
            guard let card = decode(Card.self, args.first), card.media.type == .movie,
                  card.media.hasTitleID else { return [:] }
            return await movieTrailer(card.media)
        case "download-start", "download-toggle":
            return startDownload(Array(args), sessionKey: sessionKey, toggle: command == "download-toggle")
        case "download":
            return await downloadSource(Array(args), sessionKey: sessionKey)
        case "download-progress":
            return downloadProgress(sessionKey: sessionKey, previous: args.first ?? "")
        case "mark", "mark-season":
            return await markEpisode(Array(args), sessionKey: sessionKey, wholeSeason: command == "mark-season")
        case "history":
            return await changeBrowseHistory(Array(args), sessionKey: sessionKey)
        default:
            break
        }

        var request = Request(scope: args.popFirst() ?? "", fields: Array(args))
        if request.scope == "movie-feed" {
            let values = request.fields
            guard values.count == 4, let feed = BrowseFeed(rawValue: values[0]),
                  let type = MediaType(rawValue: values[2]), feed.supports(type), values[3].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !store.settings.tmdbToken.isEmpty else { return [:] }
            request = Request(scope: "catalog", fields: ["", type.rawValue, "0", "feed", values[1]], feed: feed)
        } else if request.scope == "cycle-category" {
            let values = request.fields
            guard values.count == 4,
                  let target = cycle(["movie", "series", "recent"], current: values[1], direction: values[2])
            else { return [:] }
            request = Request(scope: "catalog", fields: [values[0], target, "0", "category", values[3]])
        } else if request.scope == "cycle-season" {
            let values = request.fields
            guard values.count == 4, let seasons = regularSeasons(values[1]),
                  let current = Int(values[2]), let target = cycle(seasons, current: current, direction: values[3])
            else { return [:] }
            request = Request(scope: "season", fields: [values[0], String(target), values[2]])
        }
        let mode = request.fields.dropFirst().first
        let feedKey = sessionKey + (mode == "series" ? "-series-feed" : "-movie-feed")
        if (request.scope == "catalog" || request.scope == "zoom-catalog"), request.feed == nil {
            request.feed = try? store.cached(BrowseFeed.self, feedKey, lifetime: 86_400)
        }
        // The episode begin action receives the prior selection to ignore duplicate events.
        // The matching load only needs the selected episode, and begin updates the prior selection.
        let identity = request.scope == "episode"
            ? Request(scope: request.scope, fields: Array(request.fields.prefix(2))) : request
        guard let token = requestToken(identity) else { return [:] }
        let key: String
        switch request.scope {
        case "episode": key = previewKey
        case "open-streams", "streams": key = filesKey
        default: key = sessionKey
        }
        do {
            let soundKey = key + "-selection-sound"
            if command == "begin" {
                var change = begin(request)
                if !change.isEmpty {
                    if request.scope == "catalog" || request.scope == "zoom-catalog" {
                        try store.cache(Data(), sessionKey + "-episode-page")
                        let launchKey = sessionKey + "-launch-grid"
                        if request.fields.dropFirst(3).first == "launch" {
                            try store.cache(token, launchKey)
                        } else if let posters = launchPosters(sessionKey), pending(launchKey, posters.token) {
                            try store.cache(Data(), launchKey)
                            change["pulse"] = ["interval": 0]
                        } else {
                            try store.cache(Data(), launchKey)
                        }
                    }
                    if ["title", "season"].contains(request.scope) {
                        try store.cache(Data(), previewKey)
                        try store.cache(Data(), previewKey + "-initial")
                        try store.cache(Data(), filesKey)
                        try store.cache(Data(), sessionKey + "-episode-page")
                        try store.cache(Data(), sessionKey + "-episode-page-ready")
                        if let card = decode(Card.self, request.fields.first), card.media.type == .series {
                            try store.cache(Data(), episodeRowsKey(sessionKey, media: card.media))
                            if request.scope == "title",
                               let cached = PosterArtwork(store: store).cachedTitleHero(card.media), cached.poster != nil,
                               let record = try? JSONEncoder().encode(cached) {
                                try? store.cache(record, episodeRailArtworkKey(sessionKey, media: card.media))
                            }
                        }
                    } else if request.scope == "episode" {
                        try store.cache(Data(), filesKey)
                        if let entry = decode(Episode.self, request.fields.dropFirst().first),
                           let selection = try? JSONEncoder().encode(entry.id) {
                            try store.cache(selection, sessionKey + "-episode-rail-selection")
                        }
                    }
                    try store.cache(token, key)
                    if request.scope == "title" {
                        try store.cache(token, artworkKey)
                        if let index = Int(request.fields.dropFirst().first ?? ""),
                           let previous = Int(request.fields.dropFirst(2).first ?? ""), index != previous {
                            if store.settings.selectionSoundEnabled { try? store.cache(token, soundKey) }
                        }
                    } else if request.scope == "episode", store.settings.selectionSoundEnabled,
                              let selected = decode(Episode.self, request.fields.dropFirst().first),
                              let previous = decode(Episode.self, request.fields.dropFirst(2).first),
                              selected.id != previous.id {
                        try? store.cache(token, soundKey)
                    }
                    if request.scope == "catalog", request.fields[3] == "feed", let feed = request.feed,
                       let data = try? JSONEncoder().encode(feed) { try? store.cache(data, feedKey) }
                    if request.scope == "zoom-catalog" {
                        saveZoom(BrowserZoom.step(from: request.fields[4], direction: request.fields[3]))
                    }
                }
                return change
            }
            guard command == "load", pending(key, token), !begin(request).isEmpty else { return [:] }
            if request.scope == "catalog", !request.fields[0].isEmpty, request.fields[3] == "reset" {
                try await Task.sleep(for: .milliseconds(230))
                guard pending(key, token) else { return [:] }
            }
            let shouldPlaySound = store.settings.selectionSoundEnabled &&
                ["title", "episode"].contains(request.scope) && pending(soundKey, token)
            if shouldPlaySound { try? store.cache(Data(), soundKey) }
            let isEpisode = request.scope == "episode"
            async let sound: Void = shouldPlaySound ? playSelectionSound(episode: isEpisode) : ()
            let change = try await load(request, sessionKey: sessionKey, token: token)
            await sound
            return pending(key, token) ? change : [:]
        } catch let error as PoppedError {
            return pending(key, token) ? failure(error.message, request: request) : [:]
        } catch {
            return pending(key, token) ? failure("Popped couldn’t load this view. Try again.", request: request) : [:]
        }
    }

    private func requestToken(_ request: Request) -> Data? {
        (try? encode(request)).map { Data(digest($0).utf8) }
    }

    private func cycle<T: Equatable>(_ options: [T], current: T, direction: String) -> T? {
        guard let index = options.firstIndex(of: current), let step = Int(direction),
              step == -1 || step == 1 else { return nil }
        return options[(index + step + options.count) % options.count]
    }

    private func regularSeasons(_ encoded: String) -> [Int]? {
        decode([Int].self, encoded)?.filter { $0 > 0 }
    }

    private func pruneLaunchCache() {
        let marker = "browse-cache-maintenance"
        guard (try? store.cached(Bool.self, marker, lifetime: 3_600)) == nil else { return }
        do {
            try store.prune([
                ("browser-", 86_400), ("catalog-search-", 900),
                (StreamQualityArtwork.cachePrefix, 604_800),
                (StreamMetadataArtwork.cachePrefix, 604_800),
                (EpisodeStillArtwork.cachePrefix, 604_800),
            ] + PosterArtwork.cacheRetention)
            try store.cache(Data("true".utf8), marker)
        } catch {}
    }

    private func launchPosters(_ sessionKey: String) -> LaunchPosters? {
        try? store.cached(LaunchPosters.self, sessionKey + "-launch-posters", lifetime: 60)
    }

    private func fetchLaunchPosters(sessionKey: String) async {
        let key = sessionKey + "-launch-posters"
        let launchKey = sessionKey + "-launch-grid"
        guard let expected = try? Data(contentsOf: store.settings.cacheDirectory.appendingPathComponent(launchKey)),
              !expected.isEmpty else { return }
        // The launch catalog action and artwork worker are both asynchronous.
        let deadline = ContinuousClock.now + .seconds(12)
        while pending(launchKey, expected), ContinuousClock.now < deadline {
            if var state = launchPosters(sessionKey), state.token == expected {
                guard !state.finished else { return }
                let missing = state.cards.indices.filter { state.cards[$0].artwork == nil }
                _ = await PosterArtwork(store: store).paths(for: missing.map { state.cards[$0].media }) { offset, path in
                    guard let path, pending(launchKey, expected) else { return }
                    state.cards[missing[offset]].artwork = path
                    state.revision += 1
                    if let payload = try? JSONEncoder().encode(state) { try? store.cache(payload, key) }
                }
                if pending(launchKey, expected) {
                    state.finished = true
                    if let payload = try? JSONEncoder().encode(state) { try? store.cache(payload, key) }
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    private func launchPosterProgress(sessionKey: String, revision: Int) -> UI {
        guard let state = launchPosters(sessionKey), pending(sessionKey + "-launch-grid", state.token) else { return [:] }
        guard state.revision != revision || state.finished else { return [:] }
        var output: UI = [:]
        if state.revision != revision, let cards = try? encode(state.cards) {
            var fields: UI = [:]
            for (index, card) in state.cards.enumerated() {
                if let path = card.artwork { fields["posterArtwork\(index)"] = ["image": image(path)] }
            }
            output = update(fields, variables: ["cards": cards, "launchPosterRevision": String(state.revision)],
                            relayout: false)
        }
        if state.finished { output["pulse"] = ["interval": 0] }
        return output
    }

    private func cachedLaunchPage(mode: String, query: String, layout: BrowserZoom,
                                  lifetime: TimeInterval) -> (cards: [Card], total: Int)? {
        guard query.isEmpty, let type = MediaType(rawValue: mode),
              let titles = client.cachedTrending(type, lifetime: lifetime) else { return nil }
        var seen = Set<String>()
        let unique = titles.filter { $0.type == type && $0.hasTitleID && seen.insert($0.id).inserted }
        let artwork = PosterArtwork(store: store)
        let cards = unique.prefix(layout.pageSize).map {
            Card(media: $0, artwork: artwork.cachedPoster(for: $0), resume: nil, fromHistory: nil)
        }
        // Show the in-cache page immediately when there is artwork to see.
        guard cards.contains(where: { $0.artwork != nil }) else { return nil }
        return (cards, unique.count)
    }

    private func initialize(_ input: String) -> UI {
        var query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var mode = store.settings.defaultMediaType.rawValue
        for type in MediaType.allCases {
            let prefix = "\(type.rawValue):"
            if query.lowercased().hasPrefix(prefix) {
                mode = type.rawValue
                query = query.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        let index = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000))
            .map { BrowserZoom.index(String($0)) } ?? BrowserZoom.defaultIndex
        let layout = BrowserZoom.layout(at: index)
        var fields = interfaceSize(index, layout)
        fields["posterStatus"] = ["hidden": true]
        fields["posterSpinner"] = ["hidden": false]
        fields["search"] = ["text": query, "font": ["size": layout.titleSize + 5]]
        let kernel = store.settings.searchIcon == "search-kernel.png"
        fields["searchIcon"] = [
            "image": ["type": "file", "src": store.settings.searchIcon, "size": ["width": kernel ? 51 : 21]],
            "constraints": ["region": "left", "size": ["width": kernel ? 47 : 27]],
        ]
        fields["searchContents"] = ["constraints": ["insets": ["left": kernel ? 0 : 7, "right": 7]]]
        fields.merge(categoryAppearance(mode)) { _, new in new }
        fields.merge(browseControlFocus("search")) { _, new in new }
        fields["rightBoundary"] = ["shortcuts": searchBoundaryShortcuts(for: query)]
        var variables: UI = ["session": UUID().uuidString, "page": "0", "category": mode,
                             "zoom": String(index), "gridCount": "0", "gridIndex": "0",
                             "cards": "[]", "selectedCard": "", "focusPosters": false,
                             "gridBorderWidth": 0, "gridFocusInset": "#FFFFFF00"]
        var replacements: UI = [:]
        if let page = cachedLaunchPage(mode: mode, query: query, layout: layout, lifetime: 86_400),
           let first = page.cards.first, let encoded = try? encode(page.cards), let selected = try? encode(first),
           let grid = try? posterGrid(page.cards, selected: 0, layout: layout, focus: "{var:focusPosters}"),
           let pointer = try? posterPointer(page.cards, layout: layout) {
            fields.merge(browseHeading(mode, query: query, feed: .trending, layout: layout)) { _, new in new }
            fields.merge(posterCaptionFields(posterCaption(first, layout: layout))) { _, new in new }
            fields["range"] = ["text": "1–\(page.cards.count) of \(page.total)"]
            fields["posterSpinner"] = ["hidden": true]
            fields["posterStatus"] = ["hidden": true]
            fields["next"] = ["enabled": page.cards.count < page.total]
            variables["gridCount"] = String(page.cards.count)
            variables["cards"] = encoded
            variables["selectedCard"] = selected
            replacements = ["posters": grid, "posterPointer": pointer]
        }
        var output = update(fields, variables: variables)
        if !replacements.isEmpty { output["replace"] = ["ids": replacements] }
        output["window"] = layout.resize
        return output
    }

    private func begin(_ request: Request) -> UI {
        let values = request.fields
        switch request.scope {
        case "catalog", "zoom-catalog":
            guard values.count >= 5, request.scope != "zoom-catalog" || values.count == 6 else { return [:] }
            let zoom = request.scope == "zoom-catalog" ? BrowserZoom.step(from: values[4], direction: values[3])
                : BrowserZoom.index(values[4])
            let layout = BrowserZoom.layout(at: zoom)
            if values[3] == "launch",
               let cached = cachedLaunchPage(mode: values[1], query: values[0], layout: layout, lifetime: 900),
               cached.cards.allSatisfy({ $0.artwork != nil }) {
                // Preload already displayed the entire fresh page.
                return [:]
            }
            let showsCachedPage = values[3] == "launch" &&
                cachedLaunchPage(mode: values[1], query: values[0], layout: layout, lifetime: 86_400) != nil
            var fields: UI = [
                "movieFeedOverlay": ["hidden": true],
                "range": ["text": ""],
                "posterSpinner": ["hidden": false],
                "posterStatus": ["hidden": true],
                "previous": ["enabled": false], "next": ["enabled": false],
            ]
            if showsCachedPage {
                fields.removeValue(forKey: "range")
                fields.removeValue(forKey: "posterSpinner")
                fields.removeValue(forKey: "next")
            }
            let paging = ["next", "previous", "feed"].contains(values[3])
            var appearance = fields.merging(categoryAppearance(values[1])) { _, new in new }
            appearance.merge(browseHeading(values[1], query: values[0], feed: request.feed, layout: layout)) { _, new in new }
            if request.scope == "catalog" && values[3] == "reset" {
                appearance["rightBoundary"] = ["shortcuts": searchBoundaryShortcuts(for: values[0])]
            }
            var variables: UI = ["category": values[1]]
            if request.scope == "zoom-catalog" || paging {
                appearance.merge(browseControlFocus(nil)) { _, new in new }
                appearance["categoryOverlay"] = ["hidden": true]
                variables.merge(browserFocusVariables(posters: true)) { _, new in new }
            }
            return update(appearance, variables: variables)
        case "title":
            guard let card = decode(Card.self, values.first), card.media.hasTitleID else { return [:] }
            let media = card.media
            let index = values.count > 1 ? Int(values[1]) ?? 0 : 0
            let previous = values.count > 2 ? Int(values[2]) ?? index : index
            let isSeries = media.type == .series
            let zoom = BrowserZoom.index(values.count > 3 ? values[3] : "1")
            let layout = BrowserZoom.layout(at: zoom)
            let movieFacts = [media.displayRelease, media.runtime?.nonEmpty, media.genres?.prefix(2).joined(separator: " · ")]
                .compactMap { $0?.nonEmpty }.joined(separator: " · ")
            var changes: UI = [
                "browser": ["hidden": !isSeries],
                "detail": ["hidden": false, "opacity": isSeries ? 0 : 1, "appearance": "dark"],
                "movieSummary": ["text": media.description ?? "", "tooltip": media.description ?? ""],
                "movieFacts": ["text": movieFacts],
                "seasonText": ["text": "Season"],
                "season": ["enabled": false],
                "seasonSummary": ["text": ""],
                "episodes": ["data": ["type": "basic", "src": []], "placeholder": ""],
                "liveEpisodeRail": ["hidden": true],
            ].merging(waitingForStreams(focus: !isSeries)) { _, new in new }
            changes.merge(posterCaptionFields(posterCaption(card, layout: layout))) { _, new in new }
            let cachedHero = isSeries ? PosterArtwork(store: store).cachedTitleHero(media) : nil
            changes.merge(movieArtwork(cachedHero, title: media.name, series: isSeries)) { _, new in new }
            if isSeries {
                changes.merge(seriesPreviewIdentity(media, artwork: cachedHero,
                                                    awaitingArtwork: cachedHero == nil && media.hasTitleID)) { _, new in new }
            }
            changes.merge(movieRatings(tmdb: nil, imdb: nil, hidden: isSeries)) { _, new in new }
            if !isSeries { changes["movieTitle"] = ["text": media.name, "hidden": false] }
            changes.merge(episodePreview(nil, still: nil)) { _, new in new }
            changes.merge(seriesLayer(files: !isSeries, series: isSeries)) { _, new in new }
            changes.merge(detailGeometry(series: isSeries, zoom: zoom, layout: layout)) { current, geometry in
                (current as? UI ?? [:]).merging(geometry as? UI ?? [:]) { _, new in new }
            }
            if index != previous {
                changes["posterTile\(previous)"] = posterFocusStyle(false)
                changes["posterTile\(index)"] = posterFocusStyle(true)
            }
            return update(changes,
                          variables: ["card": values[0], "requestedEpisode": "", "seasonNumber": "",
                                      "detailMode": media.type.rawValue, "seasons": "[]",
                                      "detailLayer": isSeries ? "preview" : "streams", "seasonOpen": "false",
                                      "gridIndex": String(index), "selectedCard": values[0],
                                      "sourceAccent": defaultSourceAccent, "movieLogoAspect": "", "activeSourceUID": "",
                                      "episodeStillPath": "", "activeEpisodeUID": "", "episodeCount": "",
                                      "seasonCycleNumber": "", "seriesOpening": isSeries ? "true" : "false"])
        case "season", "episode", "open-streams", "streams":
            guard values.count >= 2, let card = decode(Card.self, values[0]), card.media.hasTitleID else { return [:] }
            if request.scope == "episode" {
                guard values[1] != values.dropFirst(2).first,
                      let episode = decode(Episode.self, values[1]), episode.isRegular else { return [:] }
                var changes = seriesLayer(files: false).merging(episodePreview(episode, still: nil)) { _, new in new }
                changes.removeValue(forKey: "episodeThumb")
                return update(changes, variables: ["requestedEpisode": values[1], "detailLayer": "preview",
                                                   "activeEpisodeUID": episode.id])
            }
            if request.scope == "season" {
                guard card.media.type == .series, values.count == 3, let season = Int(values[1]), season > 0,
                      values[1] != values[2] else { return [:] }
                var changes = seriesLayer(files: false).merging(episodePreview(nil, still: nil)) { _, new in new }
                changes["episodes"] = ["data": ["type": "basic", "src": []], "placeholder": "", "focus": true]
                changes["liveEpisodeRail"] = ["hidden": true]
                changes["seriesNavigation"] = ["hidden": false]
                changes["season"] = ["enabled": false]
                changes["seasonText"] = ["text": seasonTitle(season)]
                return update(changes, variables: ["requestedEpisode": "", "detailLayer": "preview", "seasonOpen": "false",
                                                   "episodeStillPath": "", "activeEpisodeUID": "", "seasonCycleNumber": values[1]])
            }
            if request.scope == "open-streams" {
                guard card.media.type == .series, decode(Episode.self, values[1])?.isRegular == true else { return [:] }
                var changes = seriesLayer(files: true).merging(waitingForStreams()) { _, new in new }
                changes["streams"] = ["data": ["type": "basic", "src": []], "placeholder": "Loading files…", "focus": true]
                return update(changes, variables: ["detailLayer": "streams", "requestedEpisode": values[1]])
            }
            guard card.media.type == .movie || (values.last == "streams" && decode(Episode.self, values[1])?.isRegular == true)
            else { return [:] }
            return update(waitingForStreams())
        default:
            return [:]
        }
    }

    private func load(_ request: Request, sessionKey: String, token: Data) async throws -> UI {
        let values = request.fields
        if request.scope == "catalog" || request.scope == "zoom-catalog" {
            return try await catalog(values, zooming: request.scope == "zoom-catalog", feed: request.feed,
                                     launch: values[3] == "launch" ? (sessionKey, token) : nil)
        }
        guard let card = decode(Card.self, values.first) else { return [:] }
        switch request.scope {
        case "title", "season":
            if card.media.type == .movie {
                var result = await streams(card.media, episode: nil, sessionKey: sessionKey)
                var ids = (result["update"] as? UI)?["ids"] as? UI ?? [:]
                if var sources = ids["streams"] as? UI, let selection = sources["select"] as? String, !selection.isEmpty {
                    sources["focus"] = true
                    ids["streams"] = sources
                }
                result["update"] = ["ids": ids, "relayout": true]
                return result
            }
            let seasons = Dictionary(grouping: try await workflow.episodes(for: card.media), by: \.season)
            let seasonNumbers = seasons.keys.sorted()
            let history = (try? store.history()) ?? History()
            let resumeSeason = card.resume.map(\.season).flatMap { seasons[$0] == nil ? nil : $0 }
            let initialSeason = request.scope == "title" ? resumeSeason ?? seasonNumbers.first : Int(values[1])
            guard let number = initialSeason, let inSeason = seasons[number] else {
                let fields: UI = [
                    "episodes": ["placeholder": "No episodes available", "focus": true],
                    "streams": ["placeholder": "No episode selected"],
                    "status": streamStatus(""),
                ]
                return update(fields.merging(revealSeriesDetail) { _, new in new },
                              variables: ["seriesOpening": "false"])
            }
            let episodes = inSeason.sorted { $0.number < $1.number }
            let preferred = request.scope == "title" ? episodes.first { $0.id == card.resume?.id } : nil
            let episode = preferred ?? episodes.first { history.watched[$0.id] == nil } ?? episodes.first
            var episodeFields = episodeData(episodes, history: history, selected: episode?.id,
                                           sessionKey: sessionKey, media: card.media)
            episodeFields["focus"] = true
            var fields: UI = [
                "detailBack": ["background": categorySurface],
                "seasonText": ["text": seasonTitle(number)],
                "season": ["enabled": true],
                "seasonControl": ["background": seasonSurface],
                "seasonSummary": ["text": "\(episodes.count) \(episodes.count == 1 ? "episode" : "episodes")"],
                "episodes": episodeFields,
            ]
            let zoom = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000)) ?? BrowserZoom.defaultIndex
            let layout = BrowserZoom.layout(at: zoom)
            let opening = request.scope == "title"
            let rail = liveEpisodeRail(sessionKey: sessionKey, media: card.media, layout: layout,
                                       selected: episode?.id, takeFocus: !opening)
            if opening && rail == nil {
                fields.merge(revealSeriesDetail) { _, new in new }
            }
            episodeFields["focus"] = rail == nil
            fields["episodes"] = episodeFields
            fields["seriesNavigation"] = ["constraints": seriesNavigationConstraints(layout, count: episodes.count),
                                          "hidden": rail != nil]
            fields["liveEpisodeRail"] = rail
            let entry = episode.flatMap { try? encode($0) } ?? ""
            var still: String?
            var runtime: Int?
            if rail != nil,
               let previewToken = requestToken(Request(scope: "episode", fields: [values[0], entry])) {
                guard pending(sessionKey, token) else { return [:] }
                let previewKey = sessionKey + "-preview"
                try store.cache(previewToken, previewKey)
                try store.cache(previewToken, previewKey + "-initial")
            } else {
                async let stillRequest = episodeStill(for: episode)
                async let runtimeRequest = PosterArtwork(store: store).episodeRuntime(episode, in: card.media)
                (still, runtime) = await (stillRequest, runtimeRequest)
            }
            let preview = episodePreview(episode, still: still, runtime: runtime)
            return update(fields.merging(preview) { _, new in new },
                          variables: ["requestedEpisode": entry,
                                      "activeEpisodeUID": episode?.id ?? "",
                                      "seasonNumber": String(number), "seasons": try encode(seasonNumbers),
                                      "episodeStillPath": still ?? "", "episodeCount": String(episodes.count),
                                      "seasonCycleNumber": String(number),
                                      "seriesOpening": opening && rail != nil ? "true" : "false"])
        case "episode":
            let episode = decode(Episode.self, values[1])
            async let stillRequest = episodeStill(for: episode)
            async let runtimeRequest = PosterArtwork(store: store).episodeRuntime(episode, in: card.media)
            let (still, runtime) = await (stillRequest, runtimeRequest)
            var fields = episodePreview(episode, still: still, runtime: runtime)
            if still == nil { fields.removeValue(forKey: "episodeThumb") }
            return update(fields, variables: still.map { ["episodeStillPath": $0] } ?? [:])
        case "open-streams", "streams":
            return await streams(card.media, episode: decode(Episode.self, values[1]), sessionKey: sessionKey)
        default:
            return [:]
        }
    }

    private func catalog(_ fields: [String], zooming: Bool, feed: BrowseFeed? = nil,
                         launch: (session: String, token: Data)? = nil) async throws -> UI {
        let query = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = fields[1]
        let mediaType = MediaType(rawValue: mode) ?? .movie
        let recent = mode == "recent"
        let previousZoom = BrowserZoom.index(fields[4])
        let zoom = zooming ? BrowserZoom.step(from: fields[4], direction: fields[3]) : previousZoom
        let layout = BrowserZoom.layout(at: zoom)
        let pageSize = layout.pageSize
        let requested = max(0, Int(fields[2]) ?? 0)
        let offset = fields[3] == "next" ? 1 : fields[3] == "previous" ? -1 : 0
        let absolute = zooming ? (requested * pageSize + (Int(fields[5]) ?? 0)) : 0
        let destination = zooming ? absolute / pageSize : (fields[3] == "category" ? 0 : requested + offset)
        let page: Int
        let total: Int
        let end: Int
        let slice: [(Media, Episode?)]
        let activeFeed = !recent && query.isEmpty ? feed ?? .trending : .trending
        let artworks = PosterArtwork(store: store)
        if activeFeed != .trending {
            let data = try await artworks.browseFeed(activeFeed, type: mediaType, page: destination, pageSize: pageSize)
            page = data.page
            total = data.total
            end = data.end
            var seen = Set<String>()
            slice = data.titles.filter { seen.insert($0.id).inserted }.map { ($0, nil) }
        } else {
            let cards: [(Media, Episode?)]
            if recent {
                cards = try store.history().visibleRecent.filter {
                    query.isEmpty || $0.media.name.localizedStandardContains(query)
                        || $0.episode?.title.localizedStandardContains(query) == true
                }.map { ($0.media, $0.episode) }
            } else {
                let titles = try await (query.isEmpty ? client.trending(mediaType) : client.search(mediaType, query: query))
                var seen = Set<String>()
                cards = titles.filter { $0.type == mediaType && $0.hasTitleID && seen.insert($0.id).inserted }
                    .map { ($0, nil) }
            }
            total = cards.count
            page = max(0, min(destination, (max(1, total) - 1) / pageSize))
            end = min((page + 1) * pageSize, total)
            slice = Array(cards.dropFirst(page * pageSize).prefix(pageSize))
        }
        let start = page * pageSize
        let artwork = launch == nil ? await artworks.paths(for: slice.map(\.0))
            : slice.map { artworks.cachedPoster(for: $0.0) }
        let visible = slice.enumerated().map {
            Card(media: $0.element.0, artwork: artwork[$0.offset], resume: $0.element.1,
                 fromHistory: recent ? true : nil)
        }
        let preferred = fields[3] == "history" ? fields.dropFirst(5).first.flatMap(Int.init) ?? 0 : 0
        let selected = min(max(0, visible.count - 1), max(0, zooming ? absolute - start : preferred))
        let grid = try posterGrid(visible, selected: selected, layout: layout, focus: "{var:focusPosters}")
        let empty = recent && query.isEmpty ? "Titles you open in your player will appear here." : "No matching titles."
        var changes: UI = [
            "range": ["text": total == 0 ? "" : "\(start + 1)–\(end) of \(total)"],
            "posterStatus": ["text": empty, "hidden": !visible.isEmpty],
            "posterSpinner": ["hidden": true],
            "previous": ["enabled": page > 0], "next": ["enabled": end < total],
        ]
        changes.merge(browseHeading(mode, query: query, feed: feed, layout: layout)) { _, new in new }
        changes.merge(posterCaptionFields(visible.isEmpty ? nil : posterCaption(visible[selected], layout: layout))) { _, new in new }
        if zooming { changes.merge(interfaceSize(zoom, layout)) { _, new in new } }
        if visible.isEmpty {
            var search = changes["search"] as? UI ?? [:]
            search["focus"] = "{var:focusPosters}"
            changes["search"] = search
        }
        var output = update(changes,
                            variables: ["page": String(page), "zoom": String(zoom), "gridIndex": String(selected),
                                        "gridCount": String(visible.count), "cards": try encode(visible),
                                        "selectedCard": visible.isEmpty ? "" : try encode(visible[selected])])
        output["replace"] = ["ids": ["posters": grid, "posterPointer": try posterPointer(visible, layout: layout)]]
        if let launch {
            let finished = visible.allSatisfy { $0.artwork != nil }
            let state = LaunchPosters(token: launch.token, cards: visible, finished: finished)
            try store.cache(JSONEncoder().encode(state), launch.session + "-launch-posters")
            if !finished {
                output["pulse"] = [
                    "src": "run", "args": ["ui", "launch-poster-progress", "{var:session}", "{var:launchPosterRevision}"],
                    "interval": 0.20,
                ]
            }
        }
        if zooming { output["window"] = layout.resize }
        return output
    }

    private let defaultSourceAccent = ["light": "#00000024", "dark": "#FFFFFF30"]

    private func sourceRowsKey(_ sessionKey: String, media: Media) -> String {
        sessionKey + "-sources-" + digest(media.id)
    }

    private func nativeSourceRow(_ row: [String: String], download: DownloadProgress? = nil) -> UI {
        var fields: UI = row
        let quality = row["qualityName"] ?? "Unknown"
        let artwork = StreamQualityArtwork(store: store).path(for: quality)
        fields["streamName.text"] = artwork == nil ? quality : ""
        fields["streamQualityArtwork.opacity"] = artwork == nil ? 0 : 1
        if let artwork {
            fields["streamQualityArtwork.image"] = ["type": "file", "src": artwork]
        } else {
            fields["streamQualityArtwork.image"] = NSNull()
        }
        fields["streamQualityArtwork.tooltip"] = artwork == nil ? "" : quality
        fields["streamQualityArtwork.accessibility"] = ["label": artwork == nil ? "" : quality]
        let size = row["streamSize.text"] ?? ""
        let seeds = row["streamUsers.text"] ?? ""
        let languages = (row["languageCodes"] ?? "").split(separator: " ").map(String.init)
        // A fixed-size image keeps each row's layout attached to its data when Alfred recycles cells.
        if let path = StreamMetadataArtwork(store: store).path(size: size, seeds: seeds, languages: languages) {
            fields["streamMetadataArtwork.image"] = ["type": "file", "src": path]
        } else {
            fields["streamMetadataArtwork.image"] = NSNull()
        }
        let details = [size.nonEmpty, seeds.nonEmpty.map { "\($0) seeders" }, languages.joined(separator: ", ").nonEmpty]
        fields["streamMetadataArtwork.accessibility"] = ["label": details.compactMap { $0 }.joined(separator: " · ")]
        fields["streamMetadataArtwork.tooltip"] = languages.count > 8 ? languages.dropFirst(7).joined(separator: ", ") : ""
        fields["streamDownloadFill.image"] = NSNull()
        if let download {
            fields["streamDownloadButton.image"] = ["type": "file", "src": "source-cancel.svg",
                                                    "size": ["width": 20, "height": 20]]
            fields["streamDownloadButton.tooltip"] = "Cancel download"
            fields["streamDownloadButton.accessibility"] = ["label": "Cancel download"]
            if let percent = download.percent, percent > 0 {
                fields["streamDownloadTrack.opacity"] = 1
                fields["streamDownloadState.text"] = String(percent)
                // Fade the readout into the matching fill as the leading edge crosses it.
                fields["streamDownloadState.opacity"] = min(1, max(0, Double(98 - percent) / 6))
                if let path = progressImage(percent) {
                    fields["streamDownloadFill.image"] = ["type": "file", "src": path,
                                                         "size": ["width": 1, "height": 1]]
                }
            }
        }
        return fields
    }

    private func streams(_ media: Media, episode: Episode?, sessionKey: String) async -> UI {
        let entries = await workflow.streamRows(media, episode: episode, includeWatched: false)
        let rows: [[String: String]] = entries.compactMap { entry in
            guard let play = entry.arg else { return nil }
            let copy = entry.mods?["alt"]?.arg ?? ""
            let alternate = entry.mods?["cmd"]?.arg ?? ""
            guard let source = entry.source, let sourceKey = entry.sourceKey else { return nil }
            let uid = digest(play)
            var row = [
                "uid": uid, "sourceUID": uid, "sourceKey": sourceKey, "play": play, "copy": copy, "alternate": alternate,
                "qualityName": source.quality.nonEmpty ?? "Unknown", "streamFilename.text": source.filename,
                "languageCodes": source.languages.joined(separator: " "),
                "streamSize.text": source.size, "streamUsers.text": source.seeders,
            ]
            if media.type == .movie { row["streamAccent.background"] = "{var:sourceAccent}" }
            return row
        }
        if let cachedRows = try? JSONEncoder().encode(rows) {
            if media.type == .movie {
                try? store.cache(cachedRows, sourceRowsKey(sessionKey, media: media))
            }
            try? store.cache(cachedRows, sessionKey + "-current-sources")
        }
        let empty = rows.isEmpty
        let message = empty ? (entries.first?.subtitle ?? "No direct streams available.") : ""
        let tracked = trackedDownloads()
        let active = activeDownloads(tracked)
        let nativeRows = rows.map { row in
            nativeSourceRow(row, download: row["sourceKey"].flatMap { active[$0] })
        }
        let fields: UI = [
            "streams": ["data": ["type": "basic", "src": nativeRows], "select": rows.first?["uid"] ?? "",
                        "placeholder": empty ? (entries.first?.title ?? "No streams") : ""],
            "status": streamStatus(message),
        ]
        var output = update(fields, variables: ["downloadRevision": "", "activeSourceUID": rows.first?["uid"] ?? ""])
        if rows.contains(where: { row in tracked.contains { $0.1.sourceKey == row["sourceKey"] } }) {
            output["pulse"] = downloadPulse
        }
        return output
    }

    private func episodeStill(for episode: Episode?) async -> String? {
        guard let episode else { return nil }
        return await PosterArtwork(store: store).episodeStill(episode)
    }

    private func seriesPreviewIdentity(_ media: Media, artwork: MovieHero?, catalog: SeriesDetails.Metadata? = nil,
                                       awaitingArtwork: Bool = false) -> UI {
        let identity = artwork?.series
        let genres = (catalog?.genres?.isEmpty == false ? catalog?.genres : nil)
            ?? (identity?.genres.isEmpty == false ? identity?.genres : nil)
            ?? media.genres ?? []
        let facts = (["TV Show"] + genres.prefix(2)).joined(separator: " · ")
        let factsWidth = min(306, Int(ceil((facts as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 13),
        ]).width)) + 2)
        let cast = (identity?.cast.isEmpty == false ? identity?.cast : catalog?.cast) ?? []
        let aspect = artwork?.logoAspect.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 3.3
        let width = max(1, Int(min(220, aspect * 65)))
        let height = max(1, Int(min(65, Double(width) / aspect)))
        let wash = EpisodeStillArtwork(store: store).identityWash(color: artwork?.color ?? "#1B2224")
        let studio = identity?.studioLogo
        return [
            "seriesPreviewWash": ["image": wash.map { image($0) as Any } ?? NSNull()],
            "seriesPreviewLogo": ["hidden": artwork?.logo == nil,
                                  "image": artwork?.logo.map { image($0) as Any } ?? NSNull(),
                                  "accessibility": ["label": media.name],
                                  "constraints": ["position": "bottomleft", "size": ["width": width, "height": height]]],
            "seriesPreviewName": ["text": media.name, "hidden": awaitingArtwork || artwork?.logo != nil],
            "seriesPreviewFacts": ["text": facts, "constraints": [
                "region": "left", "size": ["width": factsWidth], "insets": ["right": 8],
            ]],
            "seriesPreviewRating": ["text": identity?.rating ?? ""],
            "seriesPreviewRatingBadge": ["hidden": identity?.rating == nil],
            "seriesCastLine": ["hidden": cast.isEmpty],
            "seriesPreviewCast": ["text": cast.prefix(3).joined(separator: ", ")],
            "seriesStudioLogo": ["hidden": studio == nil, "image": studio.map { image($0) as Any } ?? NSNull(),
                                 "accessibility": ["label": identity?.network ?? "Studio"],
                                 "tooltip": identity?.network ?? ""],
        ]
    }

    private func episodePreview(_ episode: Episode?, still: String?, runtime: Int? = nil) -> UI {
        let zoom = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000)) ?? BrowserZoom.defaultIndex
        let layout = BrowserZoom.layout(at: zoom)
        let date = episode.flatMap { $0.released ?? $0.firstAired }.map { String($0.prefix(10)) }
        let parts = date?.split(separator: "-").compactMap { Int($0) } ?? []
        let month = parts.count == 3 && (1...12).contains(parts[1]) && (1...31).contains(parts[2])
            ? DateFormatter().shortMonthSymbols[parts[1] - 1].uppercased() : ""
        let hasDate = !month.isEmpty
        let showCard = hasDate || runtime != nil
        var fields: UI = [
            "episodeThumb": episodeThumbnail(still, layout: layout, zoom: zoom),
            "episodePreviewTitle": ["text": episode?.name ?? "Select an episode"],
            "episodePreviewFacts": ["text": episode.map { "EPISODE \($0.number)" } ?? ""],
            "episodeReleaseCard": ["hidden": !showCard, "constraints": [
                "region": "left", "size": ["width": showCard ? 125 : 1],
                "insets": ["left": 16, "right": showCard ? 32 : 0, "top": 16, "bottom": 16],
            ]],
            "episodeReleaseLabel": ["hidden": !hasDate, "tooltip": date ?? ""],
            "episodeReleaseDate": ["hidden": !hasDate, "constraints": [
                "region": "top", "size": ["height": hasDate ? 86 : 1], "insets": ["top": hasDate ? 15 : 0],
            ]],
            "episodeReleaseMonth": ["text": month],
            "episodeReleaseDay": ["text": hasDate ? String(parts[2]) : ""],
            "episodeRuntimeRow": ["hidden": runtime == nil, "constraints": [
                "region": hasDate ? "bottom" : "centre", "size": ["height": 54],
            ]],
            "episodeRuntime": ["text": runtime.map { "\($0)m" } ?? ""],
        ]
        fields.merge(episodeSynopsis(episode, layout: layout)) { _, new in new }
        return fields
    }

    private func episodeSynopsis(_ episode: Episode?, layout: BrowserZoom) -> UI {
        let summary = episode?.overview?.nonEmpty ?? episode?.description?.nonEmpty ?? ""
        let text = summary.split(whereSeparator: \.isWhitespace).joined(separator: " ") as NSString
        let styled = NSAttributedString(string: text as String, attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let typesetter = CTTypesetterCreateWithAttributedString(styled)
        let width = Double(max(1, seriesCopyWidth(layout) - 2))
        var offset = 0
        var fields: UI = ["episodePreviewSummary": ["tooltip": summary]]
        for row in 0..<Self.synopsisLineLimit {
            let remaining = text.length - offset
            // Alfred tail-truncates the final label, including text beyond the fifth line.
            let count = row == Self.synopsisLineLimit - 1 || remaining == 0 ? remaining :
                min(remaining, CTTypesetterSuggestLineBreak(typesetter, offset, width))
            let line = text.substring(with: NSRange(location: offset, length: count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            fields["episodeSynopsisLine\(row)"] = ["text": line]
            offset += count
        }
        return fields
    }

    private func episodeThumbnail(_ still: String?, layout: BrowserZoom, zoom: Int) -> UI {
        guard let still else {
            return ["resize": "centre", "image": ["type": "symbol", "src": "play.rectangle", "size": ["width": 54]]]
        }
        let dimensions = seriesStillSize(layout)
        let image = EpisodeStillArtwork(store: store).path(for: still, width: dimensions.width, height: dimensions.height,
                                                         seasonWidth: seasonPickerWidths[zoom])
        return ["resize": image == nil ? "fill" : "fit", "image": ["type": "file", "src": image ?? still]]
    }

    private func episodeFacts(_ episode: Episode?) -> String {
        guard let episode else { return "" }
        let date = (episode.released ?? episode.firstAired).map { String($0.prefix(10)) }
        return [episode.code, date].compactMap { $0 }.joined(separator: " · ")
    }

    private func episodeRowsKey(_ sessionKey: String, media: Media) -> String {
        sessionKey + "-episode-rows-" + digest(media.id)
    }

    private func episodeRailArtworkKey(_ sessionKey: String, media: Media) -> String {
        episodeRowsKey(sessionKey, media: media) + "-artwork"
    }

    private func liveEpisodeRail(sessionKey: String, media: Media, layout: BrowserZoom, selected: String?,
                                 takeFocus: Bool = true) -> UI? {
        guard let rows = try? store.cached([[String: String]].self, episodeRowsKey(sessionKey, media: media),
                                           lifetime: 86_400), !rows.isEmpty,
              let artwork = try? store.cached(MovieHero.self, episodeRailArtworkKey(sessionKey, media: media),
                                              lifetime: 86_400),
              let poster = artwork.poster else { return nil }
        let package = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("Popped.alfredui")
        guard var html = try? String(contentsOf: package.appendingPathComponent("episode-rail.html"), encoding: .utf8)
        else { return nil }
        let watchedSVG = (try? String(contentsOf: package.appendingPathComponent("episode-watched.svg"), encoding: .utf8))
            ?? "✓"
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let count = rows.count
        let cells = rows.enumerated().map { index, row in
            let watched = row["watched"] == "true"
                ? "<span class=watched role=img aria-label=Watched>" + watchedSVG + "</span>" : ""
            return "<div id=ep\(index) data-index=\(index) class=episode role=option aria-selected=false>"
                + watched + escape(row["episodeName.text"] ?? "") + "<small>"
                + escape(row["episodeNumber.text"] ?? "") + "</small></div>"
        }.joined()
        let height = seriesVisibleRows(layout, count: count) * episodeRowStride - episodeRowSpacing
        let tint = String(artwork.color.prefix(7))
        let source = URL(fileURLWithPath: poster).lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            ?? "poster.png"
        let frost = PosterArtwork(store: store).episodeRailFrost(for: artwork, width: seriesPosterWidth(layout))
            .flatMap { URL(fileURLWithPath: $0).lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }
        let selection = selected ?? (try? store.cached(String.self, sessionKey + "-episode-rail-selection", lifetime: 86_400))
        let index = rows.firstIndex { $0["uid"] == selection } ?? 0
        for (token, value) in [("@COLOR@", tint), ("@POSTER@", source), ("@FROST@", frost ?? ""),
                               ("@HEIGHT@", String(height)),
                               ("@COUNT@", "\(count) " + (count == 1 ? "episode" : "episodes")),
                               ("@SELECTED@", String(index)), ("@ROWS@", cells)] {
            html = html.replacingOccurrences(of: token, with: value)
        }
        let name = sessionKey + "-episode-rail-" + digest(html) + ".html"
        guard (try? store.cache(Data(html.utf8), name)) != nil,
              let page = try? JSONEncoder().encode(name),
              (try? store.cache(page, sessionKey + "-episode-page")) != nil else { return nil }
        let url = store.settings.cacheDirectory.appendingPathComponent(name)
        let readyPage = try? store.cached(String.self, sessionKey + "-episode-page-ready", lifetime: 86_400)
        var changes: UI = ["src": url.path, "hidden": false, "opacity": readyPage == name ? 1 : 0]
        if takeFocus { changes["focus"] = true }
        return changes
    }

    private func episodeFrostRows(_ rows: [[String: String]], sessionKey: String, media: Media,
                                  layout: BrowserZoom) -> [UI] {
        let nativeRows = rows.map { row -> UI in
            var fields: UI = row
            fields["episodeMark.hidden"] = row["watched"] != "true"
            return fields
        }
        guard !rows.isEmpty, let artwork = try? store.cached(
            MovieHero.self, episodeRailArtworkKey(sessionKey, media: media), lifetime: 86_400
        ), artwork.poster != nil else { return nativeRows }
        let count = seriesVisibleRows(layout, count: rows.count)
        let posterWidth = CGFloat(seriesPosterWidth(layout))
        let posterHeight = posterWidth * 1.5
        let listHeight = count * episodeRowStride - episodeRowSpacing
        let top = layout.windowHeight - episodeRailBottomInset - listHeight
        let bands = (0..<count).map { index in
            CGRect(x: 14 / posterWidth, y: CGFloat(top + index * episodeRowStride) / posterHeight,
                   width: (posterWidth - 53) / posterWidth, height: CGFloat(episodeRowHeight) / posterHeight)
        }
        let images = PosterArtwork(store: store).episodeFrost(for: artwork, rows: bands)
        guard images.count == count else { return nativeRows }
        return nativeRows.enumerated().map { index, row in
            var fields = row
            if let path = images[min(index, count - 1)] {
                fields["episodeFrost.image"] = image(path)
            }
            return fields
        }
    }

    private func episodeFrostRefresh(sessionKey: String, media: Media, layout: BrowserZoom) -> UI? {
        guard let rows = try? store.cached([[String: String]].self, episodeRowsKey(sessionKey, media: media),
                                           lifetime: 86_400), !rows.isEmpty else { return nil }
        let frosted = episodeFrostRows(rows, sessionKey: sessionKey, media: media, layout: layout)
        let replacements = Dictionary(frosted.compactMap { row in
            (row["uid"] as? String).map { ($0, row) }
        }, uniquingKeysWith: { first, _ in first })
        return ["select": "{var:activeEpisodeUID}", "data": [
            "type": "basic", "modify": ["replace": ["autoselect": false, "srcmap": replacements]],
        ]]
    }

    private func episodeData(_ episodes: [Episode], history: History, selected: String?,
                             sessionKey: String, media: Media) -> UI {
        let rows: [[String: String]] = episodes.enumerated().map { index, item in
            let watched = history.watched[item.id] != nil
            return ["uid": item.id, "entry": (try? encode(item)) ?? "", "first": index == 0 ? "true" : "false",
                    "episodeName.text": item.name, "episodeNumber.text": episodeFacts(item),
                    "watched": watched ? "true" : "false",
                    "episodeName.tooltip": item.title + (watched ? " · Watched" : "")]
        }
        if let data = try? JSONEncoder().encode(rows) { try? store.cache(data, episodeRowsKey(sessionKey, media: media)) }
        if let selected, let data = try? JSONEncoder().encode(selected) {
            try? store.cache(data, sessionKey + "-episode-rail-selection")
        }
        let zoom = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000)) ?? BrowserZoom.defaultIndex
        let frosted = episodeFrostRows(rows, sessionKey: sessionKey, media: media, layout: .layout(at: zoom))
        return ["data": ["type": "basic", "src": frosted], "select": selected ?? ""]
    }

    private func posterBorder(width: Any) -> UI {
        ["width": width, "colour": "#FFFFFFCC"]
    }

    private func posterFocusStyle(_ focused: Bool) -> UI {
        ["border": posterBorder(width: focused ? 3 : 0), "background": posterFocusInset(focused)]
    }

    private func posterFocusInset(_ focused: Bool) -> String {
        focused ? "#FFFFFF26" : "#FFFFFF00"
    }

    private func posterGrid(_ cards: [Card], selected: Int, layout: BrowserZoom, focus: Any) throws -> UI {
        let payloads = try cards.map { try encode($0) }
        let captions = cards.map { posterCaption($0, layout: layout) }
        let tiles = cards.enumerated().map {
            tile($0.element, index: $0.offset, selected: selected, layout: layout, focusGrid: focus,
                 payloads: payloads, captions: captions)
        }
        // The toolkit captures layout properties at creation time.
        return ["type": "view", "id": "posters", "layout": "grid", "cols": layout.columns,
                "rows": layout.rows, "spacing": BrowserZoom.gridSpacing,
                "constraints": ["position": "top", "stretch": "horizontal",
                                "insets": ["top": BrowserZoom.gridTopInset], "size": ["height": layout.gridHeight]],
                "components": tiles]
    }

    private struct PosterCaption {
        let title: String
        let detail: String
        let width: Int
    }

    private func posterCaption(_ card: Card, layout: BrowserZoom) -> PosterCaption {
        let pieces = [card.media.displayRelease, card.resume?.code].compactMap { $0 }
        let detail = pieces.joined(separator: " · ")
        let size = (card.media.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
        return PosterCaption(title: card.media.name, detail: detail,
                             width: max(1, min(Int(ceil(size.width)) + 5, layout.windowWidth / 2 - 70)))
    }

    private func posterCaptionFields(_ caption: PosterCaption?) -> UI {
        captionFields(title: caption?.title ?? "", detail: caption?.detail ?? "", width: caption?.width ?? 1)
    }

    private func captionFields(title: String, detail: String, width: Any) -> UI {
        [
            "posterCaption": ["text": title, "constraints": ["region": "left", "size": ["width": width]]],
            "posterCaptionDetail": ["text": detail],
        ]
    }

    private func posterPointer(_ cards: [Card], layout: BrowserZoom) throws -> UI {
        let rows: [UI] = try cards.enumerated().map { index, card in
            let caption = posterCaption(card, layout: layout)
            return ["uid": String(index), "entry": try encode(card), "index": String(index),
                    "caption": caption.title, "detail": caption.detail, "captionWidth": caption.width]
        }
        let arguments = ["title", "{value:posterPointer.selected.entry}", "{value:posterPointer.selected.index}",
                         "{var:gridIndex}", "{var:zoom}"]
        let caption = update(captionFields(title: "{var:hoverCaption}", detail: "{var:hoverDetail}",
                                         width: "{var:hoverWidth}"))
        var pointer: UI = [
            "type": "dataview", "id": "posterPointer", "hidden": cards.isEmpty, "cols": layout.columns,
            "spacing": BrowserZoom.gridSpacing, "background": NSNull(),
            "opacity": 0, "autoadjustcontentinsets": false,
            "constraints": ["position": "top", "stretch": "horizontal",
                                "insets": ["top": BrowserZoom.gridTopInset], "size": ["height": layout.gridHeight]],
            "cell": ["height": layout.cardHeight + BrowserZoom.gridRowSlack, "root": ["type": "view", "layout": "stack", "components": []]],
            "data": ["type": "basic", "src": rows],
            "behaviour": ["selection": ["hover": true, "allowempty": true]],
            "events": [
                ["triggers": "changed", "action": [
                    "type": "json", "variables": ["hoverCaption": "{value:self.selected.caption}",
                                                  "hoverDetail": "{value:self.selected.detail}",
                                                  "hoverWidth": "{value:self.selected.captionWidth}"], "src": caption,
                ]],
                ["triggers": ["actioned", "clicked"], "action": uiRequest(arguments)],
            ],
        ]
        if cards.first?.fromHistory == true {
            pointer["menu"] = [[
                "text": "Remove from Recently Watched",
                "action": removeRecentAction(card: "{value:posterPointer.selected.entry}",
                                             index: "{value:posterPointer.selected.index}"),
            ]]
        }
        return pointer
    }

    private func tile(_ card: Card, index: Int, selected: Int, layout: BrowserZoom,
                      focusGrid: Any, payloads: [String], captions: [PosterCaption]) -> UI {
        let media = card.media
        let arguments = ["title", payloads[index], String(index), "{var:gridIndex}", "{var:zoom}"]
        let artwork: UI = [
            "type": "imageview", "id": "posterArtwork\(index)", "resize": "fit", "cornerradius": BrowserZoom.posterRadius,
            "image": image(card.artwork), "constraints": ["region": "top", "size": ["height": layout.posterHeight]],
        ]
        let showsFocus = index == selected && !(focusGrid is Bool)
        let focusedWidth: Any = showsFocus ? "{var:gridBorderWidth}" as Any : 0
        let content: UI = [
            "type": "view", "layout": "border", "id": "posterTile\(index)",
            "padding": BrowserZoom.cardPadding, "cornerradius": BrowserZoom.cardRadius,
            "border": posterBorder(width: focusedWidth),
            "background": showsFocus ? "{var:gridFocusInset}" : posterFocusInset(false),
            "constraints": ["position": "centre", "stretch": "vertical",
                            "size": ["width": layout.posterWidth + 2 * BrowserZoom.cardPadding]],
            "components": [artwork],
        ]
        let hit: UI = [
            "type": "button", "id": "posterHit\(index)", "text": "", "bordered": false,
            "focus": index == selected ? focusGrid : false, "tooltip": media.displayName,
            "accessibility": ["label": media.displayName],
            "events": [["triggers": "actioned", "action": uiRequest(arguments)]],
        ]
        var shortcuts = posterKeys(index, columns: layout.columns, payloads: payloads, captions: captions)
        if card.fromHistory == true {
            let remove = removeRecentAction(card: payloads[index], index: String(index))
            shortcuts.append(["shortcut": "⌘⌫", "action": remove])
            shortcuts.append(["shortcut": "⌘\u{7F}", "action": remove])
        }
        return [
            "type": "view", "layout": "stack",
            "constraints": ["position": "top", "stretch": "horizontal", "size": ["height": layout.cardHeight]],
            "shortcuts": shortcuts,
            "components": [content, hit],
        ]
    }

    private func removeRecentAction(card: String, index: String) -> UI {
        ["type": "script", "src": "run", "args": [
            "ui", "history", "{var:session}", "remove", card, "{value:search.text}", "{var:page}",
            "{var:zoom}", index, "{var:category}",
        ]]
    }

    private let categorySurface = ["light": "#00000012", "dark": "#FFFFFF16"]
    private let categoryFocusSurface = ["light": "#00000038", "dark": "#FFFFFF45"]

    private func gridFocusIndex(_ fields: [String]) -> Int? {
        guard fields.count == 2, let count = Int(fields[0]), count > 0 else { return nil }
        return min(count - 1, max(0, Int(fields[1]) ?? 0))
    }

    private func openBrowsePicker(_ command: String, fields: [String], sessionKey: String) -> UI {
        guard fields.count == 5 else { return [:] }
        let mode = fields[0]
        let category = command == "category-open"
        guard category || canPickFeed(mode, query: fields[1]) else { return [:] }
        let feedKey = sessionKey + (mode == "series" ? "-series-feed" : "-movie-feed")
        let feed = (try? store.cached(BrowseFeed.self, feedKey, lifetime: 86_400)) ?? .trending
        let keyboard = keyboardDefinition()
        let layout = BrowserZoom.layout(at: BrowserZoom.index(fields[2]))
        let cards = decode([Card].self, fields[4]) ?? []
        let frost = BrowseMenuArtwork(store: store).path(for: cards.map(\.artwork), layout: layout, category: category)
        var changes = browserFocusFields(category ? "category" : "movieFeedChoices", index: Int(fields[3]), takeFocus: false)
        changes[category ? "categoryMenuFrost" : "movieFeedMenuFrost"] = [
            "image": frost.map { image($0) as Any } ?? NSNull(),
        ]
        if category {
            guard let selections = keyboard?["categorySelections"] as? [String: UI],
                  let selection = selections[mode] else { return [:] }
            changes.merge(selection) { _, new in new }
            changes["categoryOverlay"] = ["hidden": false]
        } else {
            guard let choices = keyboard?["feedChoices"] as? [String: [UI]], let rows = choices[mode] else { return [:] }
            changes["movieFeedOverlay"] = ["hidden": false]
            changes["movieFeedChoices"] = ["focus": true, "select": feed.rawValue,
                                          "data": ["type": "basic", "src": rows]]
        }
        var variables = browserFocusVariables(posters: false)
        variables[category ? "activeCategoryChoice" : "activeFeedChoice"] = category ? mode : feed.rawValue
        return update(changes, variables: variables)
    }

    private func browseControlFocus(_ target: String?) -> UI {
        [
            "categoryGroup": ["background": target == "category" ? categoryFocusSurface : categorySurface],
        ]
    }

    private func browserFocusFields(_ target: String, index: Int?, takeFocus: Bool = true) -> UI {
        let posters = target == "posters"
        var fields = browseControlFocus(target)
        fields["categoryOverlay"] = ["hidden": true]
        fields["movieFeedOverlay"] = ["hidden": true]
        if let index, index >= 0 {
            fields["posterTile\(index)"] = posterFocusStyle(posters)
        }
        if takeFocus {
            let responder = posters ? "posterHit\(index ?? 0)" : target
            fields[responder] = ["focus": true]
        }
        return fields
    }

    private func browserFocusVariables(posters: Bool) -> UI {
        ["focusPosters": posters, "gridBorderWidth": posters ? 3 : 0, "gridFocusInset": posterFocusInset(posters)]
    }

    private func browserFocus(_ target: String, index: Int?, takeFocus: Bool = true) -> UI {
        update(browserFocusFields(target, index: index, takeFocus: takeFocus),
               variables: browserFocusVariables(posters: target == "posters"), relayout: false)
    }

    private func posterKeys(_ index: Int, columns: Int, payloads: [String], captions: [PosterCaption]) -> [UI] {
        [("↑", "up"), ("↓", "down"), ("←", "left"), ("→", "right")].map { key, direction in
            let output: UI
            let destination = BrowserZoom.move(index, direction: direction, columns: columns, count: payloads.count)
            if let next = destination {
                if next == index {
                    output = [:]
                } else {
                    var fields = posterCaptionFields(captions[next])
                    fields["posterTile\(index)"] = posterFocusStyle(false)
                    fields["posterTile\(next)"] = posterFocusStyle(true)
                    fields["posterHit\(next)"] = ["focus": true]
                    output = update(fields, variables: ["gridIndex": String(next), "selectedCard": payloads[next],
                                                       "focusPosters": true, "gridBorderWidth": 3,
                                                       "gridFocusInset": posterFocusInset(true)])
                }
            } else {
                output = browserFocus("search", index: index)
            }
            let updateAction: UI = ["type": "json", "src": output]
            if store.settings.selectionSoundEnabled, let next = destination, next != index {
                let soundAction: UI = ["type": "script", "src": "run",
                                       "args": ["ui", "selection-sound", "{var:session}"], "async": true]
                return ["shortcut": key, "action": [updateAction, soundAction]]
            }
            return ["shortcut": key, "action": updateAction]
        }
    }

    private func playSelectionSound(episode: Bool = false) async {
        guard store.settings.selectionSoundEnabled else { return }
        let filename = episode ? "episode-selection-tick.wav" : "selection-tick.wav"
        let sound = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("Popped.alfredui")
            .appendingPathComponent(filename)
        var soundID: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(sound as CFURL, &soundID) == kAudioServicesNoError else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            AudioServicesPlaySystemSoundWithCompletion(soundID) {
                continuation.resume()
            }
        }
        AudioServicesDisposeSystemSoundID(soundID)
    }

    private func uiRequest(_ fields: [String]) -> [UI] {
        let names = ["titleCard", "titleIndex", "titlePreviousIndex", "titleZoom"]
        let snapshot = Dictionary(uniqueKeysWithValues: zip(names, fields.dropFirst()))
        let arguments = names.map { "{var:\($0)}" }
        let routes: [(String, [String], Bool)] = [
            ("begin", ["title"] + arguments, false), ("load", ["title"] + arguments, true),
            ("movie-artwork", arguments, true),
        ]
        return [["type": "json", "variables": snapshot, "src": [:]]] + routes.map { command, arguments, background in
            ["type": "script", "src": "run",
             "args": ["ui", command, "{var:session}"] + arguments, "async": background]
        }
    }

    private func seasonMenu(_ fields: [String]) -> UI {
        guard fields.count >= 2, let seasons = regularSeasons(fields[0]), !seasons.isEmpty else { return [:] }
        let zoom = BrowserZoom.index(fields.dropFirst(2).first ?? "1")
        let menu: [UI] = seasons.map { number in
            let id = String(number)
            return ["uid": id, "number": id, "seasonChoiceText.text": seasonTitle(number)]
        }
        return update([
            "seasonOverlay": ["hidden": false],
            "seasonMenu": seasonMenuFrame(zoom: zoom, count: menu.count),
            "seasonMenuFrost": seasonMenuFrost(still: fields.dropFirst(3).first?.nonEmpty, zoom: zoom, count: menu.count),
            "seasonControl": ["background": seasonFocusSurface],
            "detailBack": ["background": categorySurface],
            "seasonChoices": ["constraints": seasonChoicesFrame(zoom: zoom),
                              "data": ["type": "basic", "src": menu], "select": fields[1], "focus": true],
        ], variables: ["seasonOpen": "true", "activeSeasonChoice": fields[1]])
    }

    private func liveEpisodeRailIsActive(_ sessionKey: String) -> Bool {
        (try? store.cached(String.self, sessionKey + "-episode-page", lifetime: 86_400)) != nil
    }

    private func seriesFocusFields(_ target: String, sessionKey: String? = nil) -> UI {
        var fields: UI = [
            "seasonOverlay": ["hidden": true],
            "seasonControl": ["background": target == "season" ? seasonFocusSurface : seasonSurface],
            "detailBack": ["background": categorySurface],
        ]
        let focusTarget = target == "episodes" && sessionKey.map(liveEpisodeRailIsActive) == true
            ? "liveEpisodeRail" : target
        fields[focusTarget] = ["focus": true]
        return fields
    }

    private func seriesFocus(_ target: String, sessionKey: String? = nil) -> UI {
        update(seriesFocusFields(target, sessionKey: sessionKey), variables: ["seasonOpen": "false"], relayout: false)
    }

    private func backToEpisode(sessionKey: String) -> UI {
        let fields = seriesLayer(files: false).merging(seriesFocusFields("episodes", sessionKey: sessionKey)) { _, new in new }
        return update(fields, variables: ["detailLayer": "preview", "seasonOpen": "false"])
    }

    private var revealSeriesDetail: UI {
        ["browser": ["hidden": true], "detail": ["opacity": 1]]
    }

    private func seriesLayer(files: Bool, series: Bool = true) -> UI {
        let backToPreview = files && series
        return [
            "episodePreview": ["hidden": files],
            "streamPanel": ["hidden": !files],
            "sourceSeasonShortcutHint": ["hidden": !backToPreview],
            "detailBack": ["background": categorySurface,
                           "accessibility": ["label": backToPreview ? "Back to episode preview" : "Back to poster grid"],
                           "tooltip": backToPreview ? "Return to episode preview" : "Return to the poster grid"],
            "seasonOverlay": ["hidden": true],
        ]
    }

    private func logoConstraints(in layout: BrowserZoom, aspect: Double?) -> UI {
        let posterWidth = layout.windowHeight / 3 * 2
        let maxWidth = min(311, max(1, posterWidth - 80))
        let maxHeight = 106
        let size: [String: Int]
        if let aspect, aspect.isFinite, aspect > 0 {
            let width = min(Double(maxWidth), Double(maxHeight) * aspect)
            size = ["width": max(1, Int(width.rounded())), "height": max(1, Int((width / aspect).rounded()))]
        } else {
            size = ["width": maxWidth, "height": maxHeight]
        }
        return ["position": "bottom", "size": size]
    }

    private func seriesPosterWidth(_ layout: BrowserZoom) -> Int {
        min(344, max(214, (layout.windowWidth + 2 * BrowserZoom.windowPadding) * 31 / 100))
    }

    private func seriesStillSize(_ layout: BrowserZoom) -> (width: Int, height: Int) {
        let width = max(1, layout.windowWidth + 2 * BrowserZoom.windowPadding - seriesPosterWidth(layout))
        let height = max(1, min(width * 9 / 16, layout.windowHeight - 112))
        return (width, height)
    }

    private func seriesCopyWidth(_ layout: BrowserZoom) -> Int {
        let width = seriesStillSize(layout).width
        return max(1, min(width / 2, width - 310))
    }

    // Keep in step with the episode row and season summary dimensions in poster_ui.py.
    private let episodeRowHeight = 53
    private let episodeRowSpacing = 3
    private let episodeRailSummaryHeight = 29
    private let episodeRailBottomInset = 14
    private var episodeRowStride: Int { episodeRowHeight + episodeRowSpacing }

    private func seriesVisibleRows(_ layout: BrowserZoom, count: Int?) -> Int {
        let posterHeight = seriesPosterWidth(layout) * 3 / 2
        let available = layout.windowHeight - posterHeight * 51 / 100 - episodeRailBottomInset - episodeRailSummaryHeight
        let capacity = max(1, (available + episodeRowSpacing) / episodeRowStride)
        return min(capacity, max(1, count ?? capacity))
    }

    private func seriesNavigationConstraints(_ layout: BrowserZoom, count: Int?) -> UI {
        let visibleRows = seriesVisibleRows(layout, count: count)
        let height = episodeRailSummaryHeight + visibleRows * episodeRowStride - episodeRowSpacing
        return ["position": "bottom", "stretch": "horizontal", "size": ["height": height],
                "insets": ["left": 14, "bottom": episodeRailBottomInset, "right": 14]]
    }

    private func detailGeometry(series: Bool, zoom: Int, layout: BrowserZoom, logoAspect: Double? = nil,
                                episodeCount: Int? = nil) -> UI {
        let posterHeight = series ? seriesPosterWidth(layout) * 3 / 2 : (layout.windowHeight / 3) * 3
        let posterWidth = series ? seriesPosterWidth(layout) : posterHeight * 2 / 3
        let padding = BrowserZoom.windowPadding
        let noInsets = ["top": 0, "left": 0, "bottom": 0, "right": 0]
        let listInsets = series ? noInsets : ["top": padding, "left": 20, "bottom": padding, "right": padding]
        let sourceInsets = series ? ["top": 68, "left": 20, "bottom": 7, "right": 18]
            : ["top": 14, "left": 14, "bottom": 14, "right": 11]
        let preview = seriesStillSize(layout)
        return [
            "detailBody": ["constraints": ["insets": noInsets]],
            "detailSidebar": ["constraints": [
                "region": "left", "size": ["width": posterWidth], "insets": ["right": 0],
            ]],
            "detailBack": ["background": categorySurface, "constraints": [
                "position": "topleft", "size": ["width": 42, "height": 42],
                "insets": ["top": 12, "left": 12],
            ]],
            "moviePanel": ["hidden": false],
            "movieLogo": ["constraints": logoConstraints(in: layout, aspect: logoAspect)],
            "moviePoster": ["constraints": ["position": "top", "stretch": "horizontal",
                                            "size": ["height": posterHeight]]],
            "detailRight": ["constraints": ["region": "centre", "insets": listInsets]],
            "seriesNavigation": ["hidden": !series, "constraints": seriesNavigationConstraints(layout, count: episodeCount)],
            "episodePane": ["hidden": !series],
            "episodeHero": ["constraints": ["region": "top", "size": ["height": preview.height]]],
            "episodePreviewCopy": ["constraints": [
                "position": "left", "stretch": "vertical",
                "size": ["width": seriesCopyWidth(layout)],
            ]],
            "streamPanel": ["constraints": ["insets": sourceInsets]],
            "seasonControl": seasonControl(series: series, zoom: zoom),
        ]
    }

    private func movieRatings(tmdb: Double?, imdb: Double?, hidden: Bool = false) -> UI {
        let scores = [("tmdbScore", "TMDB", tmdb), ("imdbScore", "IMDb", imdb)].compactMap {
            id, provider, score -> (id: String, text: String)? in
            guard let score, score.isFinite, (0.1...10).contains(score) else { return nil }
            return (id, provider + " " + String(format: "%.1f", score))
        }
        var fields: UI = ["tmdbScore": ["hidden": true], "imdbScore": ["hidden": true]]
        let hasRatings = !scores.isEmpty
        let badgeWidth = 75
        let ratingWidth = scores.count * badgeWidth + max(0, scores.count - 1) * 8
        for (index, score) in scores.enumerated() {
            fields[score.id] = [
                "hidden": false, "text": score.text,
                "constraints": ["position": "topleft", "size": ["width": badgeWidth, "height": 24],
                                "insets": ["left": index * (badgeWidth + 8)]],
            ]
        }
        fields["movieRatings"] = [
            "hidden": !hasRatings,
            "constraints": ["position": "top", "insets": ["top": 8],
                            "size": ["width": max(1, ratingWidth), "height": 24]],
        ]
        fields["movieHeader"] = ["constraints": ["position": "top", "stretch": "horizontal",
                                                 "size": ["height": hasRatings ? 172 : 140]]]
        fields["movieIdentity"] = ["hidden": hidden, "constraints": ["position": "bottom", "stretch": "horizontal",
            "insets": ["left": 40, "right": 40, "bottom": 52],
            "size": ["height": hasRatings ? 228 : 196]]]
        return fields
    }

    private func movieArtwork(_ artwork: MovieHero?, title: String, series: Bool = false) -> UI {
        let poster = artwork.flatMap(\.poster).map { image($0) as Any } ?? NSNull()
        let tint = artwork?.color.dropLast(2) ?? "#1B2224"
        let hasPoster = artwork?.poster != nil
        // The extra layer stays behind the poster, so its lower fade keeps its original depth.
        let windowTint = tint + (hasPoster ? "61" : "40")
        let posterTint = tint + (hasPoster ? (series ? "FF" : "5A") : "3A")
        var fields: UI = [
            "movieSurface": ["hidden": false, "background": windowTint],
            "moviePanel": ["background": posterTint],
            "moviePoster": ["image": poster],
        ]
        if !series {
            let logo = artwork.flatMap(\.logo).map { image($0) as Any } ?? NSNull()
            fields["movieLogo"] = ["hidden": artwork?.logo == nil, "image": logo, "accessibility": ["label": title]]
            fields["movieTitle"] = ["hidden": artwork?.logo != nil]
        }
        return fields
    }

    private let seasonPickerWidths = [186, 195, 205, 218]
    private let seasonSurface = "#FFFFFF25"
    private let seasonFocusSurface = "#FFFFFF3D"

    private func seasonControl(series: Bool, zoom: Int, focused: Bool = false) -> UI {
        ["hidden": !series, "background": focused ? seasonFocusSurface : seasonSurface,
         "constraints": ["position": "topright", "size": ["width": seasonPickerWidths[zoom], "height": 42],
                         "insets": ["top": 18, "right": 18]]]
    }

    private func seasonMenuHeight(count: Int) -> Int {
        let visible = min(5, max(1, count))
        return visible * 42 + (visible - 1) * 3 + 10
    }

    private func seasonMenuFrame(zoom: Int, count: Int) -> UI {
        ["constraints": ["position": "topright",
                         "size": ["width": seasonPickerWidths[zoom], "height": seasonMenuHeight(count: count)],
                         "insets": ["top": 47]]]
    }

    private func seasonChoicesFrame(zoom: Int) -> UI {
        let contentWidth = seasonPickerWidths[zoom] - 2 * 5
        return ["region": "left", "size": ["width": contentWidth + 17]]
    }

    private func seasonMenuFrost(still: String?, zoom: Int, count: Int) -> UI {
        let dimensions = seriesStillSize(.layout(at: zoom))
        let patch = still.flatMap {
            EpisodeStillArtwork(store: store).path(for: $0, width: dimensions.width, height: dimensions.height,
                                                    seasonWidth: seasonPickerWidths[zoom], menuHeight: seasonMenuHeight(count: count))
        }
        return ["image": patch.map { image($0) as Any } ?? NSNull()]
    }

    private func interfaceSize(_ zoom: Int, _ layout: BrowserZoom) -> UI {
        let headingAscent = NSFont.systemFont(ofSize: CGFloat(layout.titleSize + 9), weight: .semibold).ascender
        let captionAscent = NSFont.systemFont(ofSize: 13).ascender
        let captionTop = 2 + Int((headingAscent - captionAscent).rounded())
        return [
            "search": ["font": ["size": layout.titleSize + 5]],
            "categoryText": ["font": ["size": layout.metaSize + 2, "weight": "medium"]],
            "seasonText": ["font": ["size": layout.metaSize + 2, "weight": "medium"]],
            "section": ["font": ["size": layout.titleSize + 9, "weight": "semibold"]],
            "posterCaptionGroup": ["constraints": ["region": "centre",
                                                   "insets": ["top": captionTop, "left": 14, "right": 12]]],
        ]
    }

    private func saveZoom(_ index: Int) {
        if let value = try? JSONEncoder().encode(index) { try? store.cache(value, zoomKey) }
    }

    private func keyboardDefinition() -> UI? {
        let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let keyboard = root.appendingPathComponent("Popped.alfredui/keyboard.json")
        guard let data = try? Data(contentsOf: keyboard) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? UI
    }

    private func searchBoundaryShortcuts(for query: String) -> [UI] {
        guard query.isEmpty || SearchCaret.available,
              let shortcut = keyboardDefinition()?[query.isEmpty ? "emptySearchRight" : "searchRight"] as? UI else { return [] }
        return [shortcut]
    }

    private func categoryAppearance(_ mode: String) -> UI {
        let name: String
        let icon: String
        switch mode {
        case "series": (name, icon) = ("Series", "tv.svg")
        case "recent": (name, icon) = ("Recently Watched", "history.svg")
        default: (name, icon) = ("Movies", "film.svg")
        }
        return ["categoryText": ["text": name],
                "categoryIcon": ["image": ["type": "file", "src": icon, "size": ["width": 18]]],
                "standardBrowseFooter": ["hidden": mode == "recent"],
                "historyBrowseFooter": ["hidden": mode != "recent"],
                "category": ["accessibility": ["label": "Browse category, \(name)"]]]
    }

    private func changeBrowseHistory(_ fields: [String], sessionKey: String) async -> UI {
        guard fields.count == 6 || fields.count == 7 else { return [:] }
        do {
            switch fields[0] {
            case "remove":
                guard fields.count == 7, fields[6] == "recent",
                      let card = decode(Card.self, fields[1]), card.fromHistory == true else { return [:] }
                try store.changeHistory { $0.recent.removeAll { $0.media.id == card.media.id } }
            case "clear-recent":
                try store.changeHistory { $0.recent.removeAll() }
            case "clear-marks":
                try store.changeHistory { $0.watched.removeAll() }
            default:
                return [:]
            }
            let launchKey = sessionKey + "-launch-grid"
            let stopLaunchPulse = launchPosters(sessionKey).map { pending(launchKey, $0.token) } == true
            if stopLaunchPulse { try store.cache(Data(), launchKey) }
            var change = try await catalog([fields[2], "recent", fields[3], "history", fields[4], fields[5]],
                                           zooming: false)
            if stopLaunchPulse { change["pulse"] = ["interval": 0] }
            return change
        } catch {
            return update(["posterStatus": ["text": "Popped couldn’t update watch history.", "hidden": false]])
        }
    }

    private func markEpisode(_ fields: [String], sessionKey: String, wholeSeason: Bool) async -> UI {
        guard fields.count == 3, let episode = decode(Episode.self, fields[0]),
              let card = decode(Card.self, fields[1]), let season = Int(fields[2]) else { return [:] }
        do {
            let visible = (try? await workflow.episodes(for: card.media))?
                .filter { $0.season == season }.sorted { $0.number < $1.number }
            if wholeSeason && visible?.isEmpty != false {
                throw PoppedError("Popped couldn’t load episodes for this season.")
            }
            var watched = wholeSeason
            try store.changeHistory {
                if wholeSeason {
                    let now = Date()
                    for item in visible ?? [] where $0.watched[item.id] == nil {
                        $0.watched[item.id] = now
                    }
                } else {
                    watched = $0.watched[episode.id] == nil
                    $0.watched[episode.id] = watched ? Date() : nil
                }
            }
            let message = wholeSeason ? "Season marked watched." : watched ? "Episode marked watched." : "Episode marked unwatched."
            var ids: UI = [
                "status": streamStatus(message),
            ]
            if let visible, let history = try? store.history() {
                ids["episodes"] = episodeData(visible, history: history, selected: episode.id,
                                             sessionKey: sessionKey, media: card.media)
                let zoom = (try? store.cached(Int.self, zoomKey, lifetime: 31_536_000)) ?? BrowserZoom.defaultIndex
                ids["liveEpisodeRail"] = liveEpisodeRail(sessionKey: sessionKey, media: card.media,
                                                         layout: .layout(at: zoom), selected: episode.id, takeFocus: false)
            }
            return update(ids)
        } catch {
            return update(["status": streamStatus("Popped couldn’t update the watched mark.")])
        }
    }

    private func movieTrailer(_ media: Media) async -> UI {
        var address = URLComponents()
        address.scheme = "https"
        address.host = "www.youtube.com"
        var key = await client.movieTrailerKey(media)
        if key == nil {
            key = await PosterArtwork(store: store).movieTrailerKey(media)
        }
        if let key {
            address.path = "/watch"
            address.queryItems = [URLQueryItem(name: "v", value: key)]
        } else {
            let year = media.releaseInfo.flatMap { info in
                info.range(of: #"\b[0-9]{4}\b"#, options: .regularExpression).map { String(info[$0]) }
            }
            let query = [media.name, year, "trailer"].compactMap { $0 }.joined(separator: " ")
            address.path = "/results"
            address.queryItems = [URLQueryItem(name: "search_query", value: query)]
        }
        guard let url = address.url else { return [:] }
        return ["open": ["type": "url", "src": url.absoluteString]]
    }

    private func act(_ value: String) async -> UI {
        guard let selection = decode(Selection.self, value) else { return [:] }
        let result = await workflow.action(value).alfredworkflow.arg
        if result.isEmpty, case .play = selection {
            return ["finish": [:] as UI]
        }
        return update(["status": streamStatus(result)])
    }

    private func startDownload(_ fields: [String], sessionKey: String, toggle: Bool) -> UI {
        guard fields.count == 2, case .copy(let ticketKey, let index) = decode(Selection.self, fields[0]),
              !fields[1].isEmpty else {
            return ["variables": ["downloadJob": ""]]
        }
        do {
            let ticket = try store.ticket(ticketKey)
            guard ticket.urls.indices.contains(index) else { throw PoppedError("Reopen the stream list.") }
            let sourceKey = downloadSourceKey(media: ticket.media, episode: ticket.episode, url: ticket.urls[index])
            let existing = trackedDownloads().filter { _, state in
                state.result == nil && (state.sourceKey == sourceKey || state.sourceUID == fields[1])
            }
            if !existing.isEmpty {
                if toggle {
                    for (path, _) in existing { try store.cache(Data(), "cancel-" + path) }
                }
                return ["variables": ["downloadJob": ""]]
            }
            let job = UUID().uuidString
            try store.prune(prefix: "download-job-", lifetime: 90_000)
            try store.prune(prefix: "cancel-download-job-", lifetime: 90_000)
            let progress = DownloadProgress(sourceUID: fields[1], sourceKey: sourceKey, started: Date())
            try store.cache(JSONEncoder().encode(progress), downloadKey(sessionKey, job: job))
            return ["variables": ["downloadJob": job], "pulse": downloadPulse]
        } catch {
            return ["variables": ["downloadJob": ""]]
        }
    }

    private var downloadPulse: UI {
        [
            "src": "run", "args": ["ui", "download-progress", "{var:session}", "{var:downloadRevision}"],
            "now": true, "interval": 0.4,
        ]
    }

    private func downloadKey(_ sessionKey: String, job: String = "") -> String {
        "download-job-" + sessionKey + "-" + job
    }

    private func trackedDownloads() -> [(String, DownloadProgress)] {
        let paths = (try? store.files.contentsOfDirectory(atPath: store.settings.cacheDirectory.path)) ?? []
        return paths.filter { $0.hasPrefix("download-job-") }.compactMap { path in
            (try? store.cached(DownloadProgress.self, path, lifetime: 90_000)).map { (path, $0) }
        }.sorted { $0.1.started < $1.1.started }
    }

    private func activeDownloads(_ tracked: [(String, DownloadProgress)]) -> [String: DownloadProgress] {
        Dictionary(tracked.compactMap { _, state in
            state.result == nil ? (state.sourceKey ?? state.sourceUID, state) : nil
        }, uniquingKeysWith: { _, newer in newer })
    }

    private func downloadSource(_ fields: [String], sessionKey: String) async -> UI {
        guard fields.count == 3, case .copy(let key, let index) = decode(Selection.self, fields[0]),
              let job = UUID(uuidString: fields[2]) else { return [:] }
        let stateKey = downloadKey(sessionKey, job: job.uuidString)
        guard let initial = try? store.cached(DownloadProgress.self, stateKey, lifetime: 90_000) else { return [:] }
        let cancelMarker = store.settings.cacheDirectory.appendingPathComponent("cancel-" + stateKey)
        defer { try? store.files.removeItem(at: cancelMarker) }
        let message: String
        do {
            let ticket = try store.ticket(key)
            guard ticket.urls.indices.contains(index) else { throw PoppedError("Reopen the stream list.") }
            let saved = try await SourceDownload(directory: store.settings.downloadsDirectory)
                .save(ticket.urls[index], filename: fields[1], shouldCancel: {
                    FileManager.default.fileExists(atPath: cancelMarker.path)
                }) { received, expected in
                    var progress = initial
                    progress.received = received
                    progress.expected = expected
                    try? store.cache(JSONEncoder().encode(progress), stateKey)
                }
            message = "Saved \(saved) to Downloads."
        } catch let error as URLError where error.code == .cancelled {
            message = "Download canceled."
        } catch let error as PoppedError {
            message = error.message
        } catch {
            message = "Couldn’t download this source. Try refreshing the list."
        }
        var finished = initial
        finished.result = message
        try? store.cache(JSONEncoder().encode(finished), stateKey)
        return [:]
    }

    private func downloadProgress(sessionKey: String, previous: String) -> UI {
        let directory = store.settings.cacheDirectory
        let rows = (try? store.cached([[String: String]].self, sessionKey + "-current-sources", lifetime: 86_400)) ?? []
        let visibleKeys = Set(rows.compactMap { $0["sourceKey"] })
        let tracked = trackedDownloads().filter { path, state in
            path.hasPrefix(downloadKey(sessionKey)) || state.sourceKey.map(visibleKeys.contains) == true
        }
        let active = activeDownloads(tracked)
        let finished = tracked.filter { $0.1.result != nil }
        let activeRows = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, DownloadProgress)? in
            guard let uid = row["uid"], let state = active[row["sourceKey"] ?? uid] ?? active[uid] else { return nil }
            return (uid, state)
        })
        let revisionParts = activeRows.sorted { $0.key < $1.key }.map { uid, state in
            uid + ":" + String(state.percent ?? 0)
        }
        let revision = revisionParts.joined(separator: "|")
        guard revision != previous || !finished.isEmpty || active.isEmpty else { return [:] }

        let previousRows = previous.split(separator: "|").compactMap { $0.split(separator: ":").first.map(String.init) }
        let affected = Set(activeRows.keys).union(previousRows).union(finished.map { $0.1.sourceUID })
        let replacements = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, UI)? in
            guard let uid = row["uid"], affected.contains(uid) else { return nil }
            var fields = nativeSourceRow(row, download: activeRows[uid])
            if activeRows[uid] == nil { fields["streamDownloadState.text"] = "" }
            return (uid, fields)
        })
        var changes: UI = [:]
        if !replacements.isEmpty {
            changes["streams"] = ["data": ["type": "basic", "modify": [
                "replace": ["autoselect": false, "srcmap": replacements],
            ]]]
        }
        for (path, _) in finished {
            try? store.files.removeItem(at: directory.appendingPathComponent(path))
        }
        var output = update(changes, variables: ["downloadRevision": revision], relayout: false)
        if active.isEmpty { output["pulse"] = ["interval": 0] }
        return output
    }

    private func progressImage(_ percent: Int) -> String? {
        let width = 4096
        let height = 2
        let filledWidth = width * percent / 100
        let key = "download-fill-green-\(width)-\(percent).png"
        let path = store.settings.cacheDirectory.appendingPathComponent(key).path
        if store.files.fileExists(atPath: path) { return path }
        // Oversample horizontally so Alfred's stretch mode does not soften the progress edge.
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied,
                                          bytesPerRow: width * 4, bitsPerPixel: 32),
              let bytes = image.bitmapData else { return nil }
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * image.bytesPerRow + x * 4
                bytes[offset] = 43
                bytes[offset + 1] = 241
                bytes[offset + 2] = 112
                bytes[offset + 3] = x < filledWidth ? 143 : 0
            }
        }
        guard let data = image.representation(using: .png, properties: [:]),
              (try? store.cache(data, key)) != nil else { return nil }
        return path
    }

    private func pending(_ key: String, _ token: Data) -> Bool {
        (try? Data(contentsOf: store.settings.cacheDirectory.appendingPathComponent(key))) == token
    }

    private func failure(_ message: String, request: Request) -> UI {
        if request.scope == "catalog" || request.scope == "zoom-catalog" {
            return update(["range": ["text": ""], "posterSpinner": ["hidden": true],
                           "posterStatus": ["text": message, "hidden": false]])
        }
        var fields: UI = ["status": streamStatus(message), "streams": ["placeholder": "Streams unavailable"],
                          "episodes": ["placeholder": "Episodes unavailable"]]
        if request.scope == "title", decode(Card.self, request.fields.first)?.media.type == .series {
            fields.merge(revealSeriesDetail) { _, new in new }
            fields["episodes"] = ["placeholder": "Episodes unavailable", "focus": true]
        }
        return update(fields, variables: ["seriesOpening": "false"])
    }

    private func streamStatus(_ message: String) -> UI {
        ["text": message, "hidden": message.isEmpty, "constraints": [
            "region": "bottom", "size": ["height": message.isEmpty ? 1 : 34],
        ]]
    }

    private func waitingForStreams(focus: Bool = false) -> UI {
        [
            "streams": ["data": ["type": "basic", "src": []], "placeholder": "Loading streams…", "focus": focus],
            "status": streamStatus(""),
        ]
    }

    private func update(_ fields: UI, variables: UI = [:], relayout: Bool = true) -> UI {
        ["variables": variables, "update": ["ids": fields, "relayout": relayout]]
    }

    private func image(_ path: String?) -> UI {
        if let path { return ["type": "file", "src": path] }
        return ["type": "file", "src": "poster-placeholder.png"]
    }

    private func canPickFeed(_ mode: String, query: String) -> Bool {
        MediaType(rawValue: mode) != nil && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !store.settings.tmdbToken.isEmpty
    }

    private func browseHeading(_ mode: String, query: String, feed: BrowseFeed?, layout: BrowserZoom) -> UI {
        let title = heading(mode, query: query, feed: feed)
        let showPicker = canPickFeed(mode, query: query)
        let font = NSFont.systemFont(ofSize: CGFloat(layout.titleSize + 9), weight: .semibold)
        let textWidth = Int(ceil((title as NSString).size(withAttributes: [.font: font]).width))
        return [
            "section": ["text": title],
            "sectionHeading": ["constraints": ["region": "left", "insets": ["top": 3, "left": 5],
                                                "size": ["width": textWidth + (showPicker ? 34 : 6)]]],
            "movieFeedPicker": ["hidden": !showPicker],
            "browseKeys": ["text": keyboardDefinition()?[showPicker ? "browseKeysWithLists" : "browseKeys"] ?? ""],
        ]
    }

    private func heading(_ mode: String, query: String, feed: BrowseFeed? = nil) -> String {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return "Search Results" }
        if mode == "recent" { return "Recently Watched" }
        return (feed ?? .trending).heading(for: MediaType(rawValue: mode) ?? .movie)
    }

    private func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
        guard let text else { return nil }
        return try? JSONDecoder().decode(type, from: Data(text.utf8))
    }
}
