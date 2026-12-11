![Popped showing a movie poster next to its source list](Previews/movie-sources.png) <!-- GitHub preview -->

# Popped for Alfred 6

Popped is a **[Stremio](https://stremio.zendesk.com/hc/en-us/articles/115003378251-What-is-Stremio) add-on browser for Alfred 6**, built with the Alfred UI Toolkit. Browse movies and series, then open streams from your configured Stremio add-on in your preferred player.

![Popped browsing Popular Movies in the poster grid](Previews/popular-movies.png) <!-- GitHub preview -->

## Install and configure

1. Download [**Popped.alfredworkflow**](https://github.com/ayala/popped/releases/latest/download/Popped.alfredworkflow), open it, and choose to update the workflow if Alfred already has it. The workflow requires Alfred 6 with Powerpack on macOS 13 or later. The package includes an Apple silicon and Intel executable.
2. For playback, open **Alfred → Workflows → Popped → Configure Workflow** and enter your Stremio add-on manifest URL. Discovery works with the field blank. Use an add-on that supplies direct HTTP(S) links to titles you have access to.
3. The default player is IINA and the alternate is VLC. Configure either with its app name or an absolute path to its `.app`.
4. For TMDB artwork, copy either the **API Key** or the **API Read Access Token** from your [TMDB account’s API settings](https://www.themoviedb.org/settings/api) into **TMDB API Key or Read Access Token**. This field is optional. Alfred saves configured values in its workflow preferences, so keep those settings private.
5. **Start In** in Alfred’s workflow configuration selects Movies or Series at launch. Movies is the default. A `movie:` or `series:` search prefix overrides it for that launch.
6. To use the workflow’s popcorn kernel in the search field, set **Search field icon** to **Popcorn Kernel**.

The update uses the existing workflow bundle ID, manifest and player settings, and watch history storage.

## Use

- In Alfred, type **popped** and press **Return**. Search within Movies, Series, or Recently Watched using the category picker. Clear the search to browse the current category. You can also launch a search with **popped Charade**.
- Hover over a poster or move to it with the arrow keys to read its title and year beside the browse heading.
- Select a poster and press **Return** or click it. Movie sources appear alongside the artwork. In a series, open an episode to see its sources.
- Select a source to reveal its Play and Download buttons. Downloads go to the Downloads folder. The row shows progress and the Download button becomes Cancel while it runs.
- Recently Watched tracks the last 30 titles handed off to a player and remembers the most recently opened episode per series. Right-click a poster or press **Command–Delete** while it’s focused to remove it. Use **Manage History** to clear the list or reset episode marks. Right-click an episode to toggle its watched mark or mark the whole season watched.

### Keyboard controls

- Press **⌘L** to focus search from anywhere in the poster browser, including movie and series details. From details, it returns to the same browse page before focusing search. **⌘F** also focuses search in the poster grid. Press **→** from an empty search field to focus the category control. With text entered, **→** at the end of the query uses macOS Accessibility access for the caret handoff. **Tab** reaches the category control from search without that access.
- In Browse, **⌘↑ / ⌘↓** cycle through Movies, Series, and Recently Watched. Press **Return** or **Space** on the category control to open its menu. Use **↑/↓** to move, **Return** to select, and **Escape** to close it.
- Press **↓** from search or the closed category control to focus the poster grid. Use the arrow keys to move and **Return** to open a focused poster. **↑** from the top row returns to search. Use **⌘← / ⌘→** to change pages and **⌘Delete** on a focused Recently Watched poster to remove it.
- In Series Details, **⌘↑ / ⌘↓** change seasons. Use **↑/↓** to preview episodes and **Return** to open the selected episode’s sources. Use **→** from Episodes or Sources, or press **⌘K**, to focus the Season picker. **Return** opens the picker, **↑/↓** move through seasons, and **Escape** or **←** closes it. **⌘M** toggles the current episode’s watched mark.
- In Sources, use **↑/↓** to select a file, **Return** to play, **⌥Return** to copy its URL, and **⌘Return** for the alternate player. **⌘R** reloads sources and **⌘⇧↓** downloads the selected file.
- In Movie Details, **⌘T** opens the YouTube trailer. If the catalog and TMDB have no trailer, it searches YouTube for the movie title, release year when available, and “trailer.”
- With a TMDB key configured, click the chevron next to the Movies or Series heading or press **⌘K** to open the list picker. Movies offers Trending Movies, Now Playing, Popular, Top Rated, and Upcoming. Series offers Trending Series, Airing Today, On the Air, Popular, and Top Rated. Series playlists exclude News, Talk, and Game Shows when the catalog tags them. Title search still includes them. The menus use a frosted blur from the visible poster artwork. Use **↑/↓** to move, **Return** to choose, and **Escape** to close.
- **Escape**, **⌘[**, or the Back control returns from episode sources to the episode preview, or from details to the poster grid. **←** also goes back from Sources.
- **⌘+ / ⌘−** resize the whole Popped window within the available display area. **⌘=** also zooms in, and **⌘0** restores the default size. The poster grid reflows for each size.

## Artwork and playback

Popped uses catalog metadata for its default browse lists, title search, and episode details. Stream links come from the Stremio add-on you configure in Alfred. When configured, TMDB supplies additional browse lists and looks up poster artwork using the title’s IMDb ID and media type. Popped uses the catalog poster when TMDB is unavailable or has no usable match, and caches portrait artwork locally. Artwork credentials are used only for the matching API request and are excluded from results, cached images, and the package.

Movie details use a 2:3 TMDB poster tagged with no language and load the title logo separately. The lower poster gradually blurs and darkens behind the metadata while detected faces stay sharp and fades into a translucent tint sampled from the artwork. When TMDB has no eligible portrait, the title and metadata remain visible over Alfred’s glass. Movie detail artwork requires a TMDB API key or read token. The selected movie source row uses a color sampled from the poster. TMDB and IMDb scores appear beneath the runtime when available. When the catalog supplies a TMDB ID in search or full title metadata, Popped fetches the TMDB score and artwork in one request and checks that the result matches the IMDb title. Sources load independently of the artwork.

Series previews use the catalog’s episode still when available. If it cannot be loaded, Popped can use the matching TMDB still with your configured read token. Episodes without an available image show a placeholder.

This product uses the TMDB API but is not endorsed or certified by TMDB. [TMDB attribution guidance](https://developer.themoviedb.org/docs/faq)

Popped sends Stremio movie or episode IDs to the configured add-on. It opens direct HTTP(S) links. Torrent hashes, YouTube IDs, external pages, and proxy-header streams are skipped. The player handles formats, codecs, and playback after launch. Episode marks are manual and local to Alfred.

The browser opens inside Alfred using native blur. Its glass appearance depends on the Alfred theme and macOS display accessibility settings.

## Build and verify

On macOS with Xcode Command Line Tools and Python 3, run `python3 build.py` from this directory. Run `python3 test_workflow.py` to check the package, public catalog search and poster downloads, and local TMDB and Stremio fixtures. Add `--offline` to skip public requests.
