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

#### Browse

| Shortcut | Action |
| --- | --- |
| **⌘L** | Focus search. From Details, return to the same browse page and focus search. |
| **⌘F** | Focus search from the poster grid. |
| **Tab** or **→** from Search | Focus the media picker. With a typed query, **→** works at the end of the text and requires macOS Accessibility access. |
| **⌘↑ / ⌘↓** | Switch between Movies, Series, and Recently Watched. |
| **Return** or **Space** on the media picker | Open the media menu. |
| **⌘K** | Open the Movies or Series list picker when a TMDB key is configured. You can also click the chevron beside the list name. |
| **↑ / ↓**, **Return**, **Escape** in an open menu | Move through options, choose one, or dismiss the menu. |
| **↓** from Search or the closed media picker | Focus the poster grid. |
| **Arrow keys** / **Return** in the grid | Move between posters or open the focused title. Press **↑** from the top row to return to Search. |
| **⌘← / ⌘→** | Go to the previous or next page. |
| **⌘Delete** in Recently Watched | Remove the focused title from history. |

The Movies list picker offers Trending Movies, Now Playing, Popular, Top Rated, and Upcoming. The Series picker offers Trending Series, Airing Today, On the Air, Popular, and Top Rated. Series lists exclude titles tagged News, Talk, or Game Show. Title search still includes them. The menus use a frosted blur from the visible poster artwork.

#### Details

| Shortcut | Action |
| --- | --- |
| **⌘T** in Movie Details | Open the YouTube trailer. If the catalog and TMDB have no trailer, search YouTube for the title, release year when available, and “trailer.” |
| **⌘↑ / ⌘↓** in Series Details | Change seasons. |
| **↑ / ↓** in Episodes | Preview the previous or next episode. |
| **Return** in Episodes | Open sources for the selected episode. |
| **→** or **⌘K** in Episodes or Series Sources | Focus the Season picker. Press **Return** to open it, **↑ / ↓** to move, and **Escape** or **←** to close. |
| **⌘M** | Toggle the current episode’s watched mark. |
| **Escape** or **⌘[** | Return from Details to the poster grid. |

#### Sources

| Shortcut | Action |
| --- | --- |
| **↑ / ↓** | Select a source. |
| **Return** | Play the selected source. |
| **⌥Return** | Copy the source URL. |
| **⌘Return** | Open in the alternate player. |
| **⌘R** | Reload sources. |
| **⌘⇧↓** | Download the selected source. |
| **Escape**, **⌘[**, or **←** | Return to the episode preview for series or the poster grid for movies. |

#### Window

| Shortcut | Action |
| --- | --- |
| **⌘+** or **⌘=** | Zoom in. |
| **⌘−** | Zoom out. |
| **⌘0** | Restore the default window size. |

Zoom resizes the whole Popped window within the available display area, and the poster grid reflows at each size.

## Artwork and playback

Popped uses catalog metadata for its default browse lists, title search, and episode details. Stream links come from the Stremio add-on you configure in Alfred. When configured, TMDB supplies additional browse lists and looks up poster artwork using the title’s IMDb ID and media type. Popped uses the catalog poster when TMDB is unavailable or has no usable match, and caches portrait artwork locally. Artwork credentials are used only for the matching API request and are excluded from results, cached images, and the package.

Movie details use a 2:3 TMDB poster tagged with no language and load the title logo separately. The lower poster gradually blurs and darkens behind the metadata while detected faces stay sharp and fades into a translucent tint sampled from the artwork. When TMDB has no eligible portrait, the title and metadata remain visible over Alfred’s glass. Movie detail artwork requires a TMDB API key or read token. The selected movie source row uses a color sampled from the poster. TMDB and IMDb scores appear beneath the runtime when available. When the catalog supplies a TMDB ID in search or full title metadata, Popped fetches the TMDB score and artwork in one request and checks that the result matches the IMDb title. Sources load independently of the artwork.

Series previews use the catalog’s episode still when available. If it cannot be loaded, Popped can use the matching TMDB still with your configured read token. Episodes without an available image show a placeholder.

This product uses the TMDB API but is not endorsed or certified by TMDB. [TMDB attribution guidance](https://developer.themoviedb.org/docs/faq)

## Build and verify

On macOS with Xcode Command Line Tools and Python 3, run `python3 build.py` from this directory. Run `python3 test_workflow.py` to check the package, public catalog search and poster downloads, and local TMDB and Stremio fixtures. Add `--offline` to skip public requests.
