import Foundation

struct Workflow {
    let settings: Settings
    let system: SystemActions
    let store: Store
    let client: Client
    private let backToHome = FilterItem("Back to Popped", nil, .query(""))

    init(settings: Settings, system: SystemActions) {
        self.settings = settings
        self.system = system
        store = Store(settings: settings)
        client = Client(settings: settings, store: store)
    }

    func filter(_ input: String) async -> FilterOutput {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if query.hasPrefix("> ") {
                let parts = query.split(separator: "|", maxSplits: 1)
                let pageQuery = parts[0].trimmingCharacters(in: .whitespaces)
                let term = parts.dropFirst().first?.trimmingCharacters(in: .whitespaces) ?? ""
                let page = try store.page(named: pageQuery)
                do {
                    return FilterOutput(items: try await render(page, query: pageQuery, term: term))
                } catch let error as PopcornError {
                    return FilterOutput(items: [FilterItem("Popped", error.message), back(for: page)])
                }
            }
            if query.isEmpty { return FilterOutput(items: home()) }
            return FilterOutput(items: try await search(query))
        } catch let error as PopcornError {
            return FilterOutput(items: [FilterItem("Popped", error.message), backToHome])
        } catch {
            return FilterOutput(items: [FilterItem("Popped", "Could not read or write Popped’s local data."), backToHome])
        }
    }

    func action(_ argument: String) async -> ActionOutput {
        do {
            let selection = try JSONDecoder().decode(Selection.self, from: Data(argument.utf8))
            return try await perform(selection)
        } catch let error as PopcornError {
            return ActionOutput(message: error.message)
        } catch {
            return ActionOutput(message: "Popped could not complete the action.")
        }
    }

    private func openQuery(_ query: String) -> ActionOutput {
        ActionOutput(query: query.isEmpty ? "popcornlist" : "popcornlist \(query)")
    }

    private func home() -> [FilterItem] {
        [
            FilterItem("Trending Movies", "Browse the Cinemeta movie chart", .page(.trending(.movie))),
            FilterItem("Trending Series", "Browse the Cinemeta series chart", .page(.trending(.series))),
            FilterItem("Recently Watched", "Reopen the last movie or episode sent to your player", .page(.recent)),
        ]
    }

    private func search(_ query: String) async throws -> [FilterItem] {
        let prefixes: [(String, MediaType)] = [("movie:", .movie), ("series:", .series)]
        for (prefix, type) in prefixes where query.lowercased().hasPrefix(prefix) {
            let term = String(query.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if term.isEmpty { return [FilterItem("Search \(type.label) Titles", "Type a title after \(prefix)")] }
            let rows = mediaRows(try await client.search(type, query: term), back: query)
            return rows.isEmpty ? [FilterItem("No matches", "Try a different title.")] : rows
        }

        let (movieResult, seriesResult) = await client.searchCatalogs(query)
        if case .failure(let error) = movieResult, case .failure = seriesResult { throw error }
        let movieRows = mediaRows((try? movieResult.get()) ?? [], back: query, limit: 35)
        let seriesRows = mediaRows((try? seriesResult.get()) ?? [], back: query, limit: 35)
        var rows: [FilterItem] = []
        for index in 0..<max(movieRows.count, seriesRows.count) {
            if index < movieRows.count { rows.append(movieRows[index]) }
            if index < seriesRows.count { rows.append(seriesRows[index]) }
        }
        if case .failure = movieResult { rows.append(FilterItem("Movie results unavailable", "Try again in a moment.")) }
        if case .failure = seriesResult { rows.append(FilterItem("Series results unavailable", "Try again in a moment.")) }
        return rows.isEmpty ? [FilterItem("No matches", "Try a different title.")] : rows
    }

    private func render(_ page: Page, query: String, term: String) async throws -> [FilterItem] {
        let rows: [FilterItem]
        switch page {
        case .trending(let type):
            let media = try await client.trending(type)
            rows = mediaRows(media.filter { matches($0.name, term) }, back: query)
        case .recent:
            let history = try store.history()
            rows = history.visibleRecent.filter { matches("\($0.media.name) \($0.episode?.title ?? "")", term) }.map {
                let media = $0.media
                let episode = $0.episode
                let title = [media.name, episode?.title].compactMap { $0 }.joined(separator: " › ")
                return FilterItem(title, "Opened \($0.playedAt.formatted(date: .abbreviated, time: .omitted))",
                                  .page(.streams(media, episode, query)),
                                  modifiers: ["alt": ("Remove from recently watched", .removeRecent(media.id))])
            } + [FilterItem("Clear History…", "Manage recently watched titles and episode marks", .page(.clearHistory))]
        case .series(let media, _):
            let history = try store.history()
            let episodes = try await episodes(for: media)
            let seasons = Dictionary(grouping: episodes, by: \.season)
            rows = seasons.keys.sorted().filter { matches(seasonTitle($0), term) }.map { season in
                let items = seasons[season, default: []]
                let count = items.count(where: { history.watched[$0.id] != nil })
                return FilterItem(seasonTitle(season), "\(count) of \(items.count) watched",
                                  .page(.season(media, season, .all, query)),
                                  modifiers: ["alt": ("Mark season as watched", .markSeason(media, season, query))])
            }
        case .season(let media, let season, let filter, let parent):
            rows = try await seasonRows(media, season: season, filter: filter, parent: parent,
                                        query: query, term: term)
        case .streams(let media, let episode, _):
            rows = await streamRows(media, episode: episode, query: query, term: term)
        case .clearHistory:
            rows = [
                FilterItem("Clear Recently Watched", "Remove all recent playback entries", .clearRecent),
                FilterItem("Clear Watched Episode Marks", "Reset watched status for all episodes", .clearWatched),
            ]
        }
        let results = rows.isEmpty ? [FilterItem("Nothing to show", "Try another title or filter.")] : rows
        return results + [back(for: page)]
    }

    private func mediaRows(_ media: [Media], back: String, limit: Int = 100) -> [FilterItem] {
        var seen = Set<String>()
        return media.filter {
            $0.hasTitleID && seen.insert($0.id).inserted
        }.prefix(limit).map { item in
            let target: Page = item.type == .movie ? .streams(item, nil, back) : .series(item, back)
            let subtitle = [item.type.label, item.displayRelease].compactMap { $0 }.joined(separator: " · ")
            return FilterItem(item.name, subtitle, .page(target))
        }
    }

    func episodes(for media: Media) async throws -> [Episode] {
        guard media.hasTitleID else {
            throw PopcornError("Cinemeta did not provide a usable series ID.")
        }
        return (try await client.series(media)).videos?.filter(\.isRegular) ?? []
    }

    private func seasonRows(_ media: Media, season: Int, filter: EpisodeFilter, parent: String,
                            query: String, term: String) async throws -> [FilterItem] {
        guard season > 0 else { return [] }
        let history = try store.history()
        let all = try await episodes(for: media).filter { $0.season == season }
        let rows: [FilterItem] = all.sorted { $0.number < $1.number }.compactMap { episode in
            let watched = history.watched[episode.id] != nil
            let visible = filter == .all || (filter == .watched) == watched
            guard visible, matches(episode.title, term) else { return nil }
            let status = watched ? "Watched" : "Unwatched"
            let date = (episode.released ?? episode.firstAired).map { String($0.prefix(10)) }
            return FilterItem(episode.title, [status, date].compactMap { $0 }.joined(separator: " · "),
                              .page(.streams(media, episode, query)),
                              modifiers: ["alt": (
                                watched ? "Mark as unwatched" : "Mark as watched",
                                .mark(episode, !watched, query)
                              )])
        }
        let filterRows = EpisodeFilter.allCases.filter { $0 != filter }.map {
            FilterItem($0 == .all ? "Show All Episodes" : "Show \($0.label) Only",
                       "Filter \(seasonTitle(season).lowercased())",
                       .page(.season(media, season, $0, parent)))
        }
        return (rows.isEmpty ? [FilterItem("No episodes to show", "Choose another episode filter.")] : rows)
            + filterRows + [
                FilterItem("Mark Season as Watched", "\(all.count) episodes",
                           .markSeason(media, season, query)),
            ]
    }

    func streamRows(_ media: Media, episode: Episode?, query: String = "", term: String = "",
                    includeWatched: Bool = true) async -> [FilterItem] {
        guard episode?.isRegular ?? true else { return [] }
        var rows: [FilterItem]
        do {
            let streams = try await client.streams(media, episode: episode)
            let direct = streams.compactMap { stream -> (Stream, URL)? in
                stream.directURL.map { (stream, $0) }
            }
            if direct.isEmpty {
                rows = [FilterItem("No direct streams available",
                                   streams.isEmpty ? "The configured providers returned no sources for this title." :
                                    "The configured providers returned sources that require a compatible player.")]
            } else {
                let shown = direct.filter { matches([$0.0.label, $0.0.details ?? ""].joined(separator: " "), term) }
                if shown.isEmpty {
                    rows = [FilterItem("No matching streams", "Try a different filter.")]
                } else {
                    let key = try store.saveTicket(StreamTicket(media: media, episode: episode, urls: shown.map(\.1)))
                    rows = shown.enumerated().map { index, entry in
                        var modifiers: [String: (String, Selection)] = ["alt": ("Copy stream URL", .copy(key, index))]
                        if !settings.alternatePlayer.isEmpty && settings.alternatePlayer != settings.player {
                            modifiers["cmd"] = ("Open in \(settings.alternatePlayer)", .play(key, index, true))
                        }
                        let subtitle = [entry.0.providerLabel, "Open in \(settings.player)", entry.0.details].compactMap { $0 }.joined(separator: " · ")
                        return FilterItem(entry.0.label, subtitle, .play(key, index, false), modifiers: modifiers,
                                          source: includeWatched ? nil : StreamPresentation(entry.0),
                                          sourceKey: includeWatched ? nil : downloadSourceKey(media: media, episode: episode, url: entry.1))
                    }
                }
            }
        } catch let error as PopcornError {
            rows = [FilterItem("Streams unavailable", error.message)]
        } catch {
            rows = [FilterItem("Streams unavailable", "Popped could not prepare stream links.")]
        }
        if includeWatched, let episode {
            do {
                let watched = try store.history().watched[episode.id] != nil
                rows.append(FilterItem(watched ? "Mark as Unwatched" : "Mark as Watched", episode.title,
                                       .mark(episode, !watched, query)))
            } catch {
                rows.append(FilterItem("Watched status unavailable", "Popped could not read local watch history."))
            }
        }
        return rows
    }

    private func back(for page: Page) -> FilterItem {
        switch page {
        case .trending, .recent:
            return backToHome
        case .clearHistory:
            return FilterItem("Back to Recently Watched", nil, .page(.recent))
        case .series(_, let parent), .season(_, _, _, let parent), .streams(_, _, let parent):
            return FilterItem("Back", nil, .query(parent))
        }
    }

    private func matches(_ text: String, _ term: String) -> Bool {
        term.isEmpty || text.localizedStandardContains(term)
    }

    func perform(_ selection: Selection) async throws -> ActionOutput {
        switch selection {
        case .page(let page):
            return openQuery(try store.savePage(page))
        case .query(let query):
            return openQuery(query)
        case .play(let key, let index, let alternate):
            let ticket = try store.ticket(key)
            let player = alternate ? settings.alternatePlayer : settings.player
            guard !player.isEmpty, ticket.urls.indices.contains(index) else {
                throw PopcornError("Reopen the stream list and select a player.")
            }
            let url = ticket.urls[index]
            try system.play(url, player)
            if url.absoluteString == NuvioRepository.sampleURL { return .done }
            do {
                try store.recordPlayback(ticket)
            } catch {
                return ActionOutput(message: "The player opened. Popped could not update Recently Watched.")
            }
            return .done
        case .copy(let key, let index):
            let ticket = try store.ticket(key)
            guard ticket.urls.indices.contains(index) else { throw PopcornError("Reopen the stream list.") }
            try system.copy(ticket.urls[index])
            return ActionOutput(message: "Stream URL copied.")
        case .mark(let episode, let watched, let query):
            try store.changeHistory { $0.watched[episode.id] = watched ? Date() : nil }
            return openQuery(query)
        case .markSeason(let media, let season, let query):
            let ids = try await episodes(for: media).filter { $0.season == season }.map(\.id)
            let now = Date()
            try store.changeHistory { history in
                for id in ids where history.watched[id] == nil { history.watched[id] = now }
            }
            return openQuery(query)
        case .removeRecent(let id):
            try store.changeHistory { $0.recent.removeAll { $0.media.id == id } }
            return openQuery(try store.savePage(.recent))
        case .clearRecent:
            try store.changeHistory { $0.recent.removeAll() }
            return openQuery(try store.savePage(.recent))
        case .clearWatched:
            try store.changeHistory { $0.watched.removeAll() }
            return openQuery(try store.savePage(.recent))
        }
    }
}

func runWorkflow(_ args: [String], settings: Settings, system: SystemActions) async throws {
    let workflow = Workflow(settings: settings, system: system)
    let argument = args.dropFirst(2).first ?? ""
    let encoder = JSONEncoder()
    let result: Data
    switch args.dropFirst().first {
    case "filter":
        result = try await encoder.encode(workflow.filter(argument))
    case "action":
        result = try await encoder.encode(workflow.action(argument))
    case "ui":
        let response = await PosterBrowser(workflow: workflow).run(Array(args.dropFirst(2)))
        result = try JSONSerialization.data(withJSONObject: response)
    default:
        FileHandle.standardError.write(Data("Usage: popcorn filter [query] | popcorn action [result]\n".utf8))
        exit(2)
    }
    FileHandle.standardOutput.write(result + Data([10]))
}
