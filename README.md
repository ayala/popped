![Popped showing a movie poster next to its source list](Previews/movie-sources.webp) <!-- GitHub preview -->

# Popped for Alfred 6

Popped is a **[Stremio](https://stremio.zendesk.com/hc/en-us/articles/115003378251-What-is-Stremio) add-on browser for Alfred 6**, built with the Alfred UI Toolkit. Browse movies and series, then open streams from your configured Stremio add-on in your preferred player.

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

![Popped browsing Popular Movies in the poster grid](Previews/popular-movies.webp) <!-- GitHub preview -->

### Keyboard controls

#### Browse

<img src="Previews/Keycaps/command-l.png" alt="⌘ L" width="48" height="26" align="middle"> Focus search from anywhere<br>
<img src="Previews/Keycaps/command-f.png" alt="⌘ F" width="49" height="26" align="middle"> Focus search from the poster grid<br>
<img src="Previews/Keycaps/command-up.png" alt="⌘ ↑" width="51" height="26" align="middle"> <img src="Previews/Keycaps/command-down.png" alt="⌘ ↓" width="51" height="26" align="middle"> Switch between Movies, Series, and Recently Watched<br>
<img src="Previews/Keycaps/command-k.png" alt="⌘ K" width="50" height="26" align="middle"> Open the Movies or Series list picker when a TMDB key is configured<br>
<img src="Previews/Keycaps/command-left.png" alt="⌘ ←" width="51" height="26" align="middle"> <img src="Previews/Keycaps/command-right.png" alt="⌘ →" width="51" height="26" align="middle"> Go to the previous or next page<br>
<img src="Previews/Keycaps/command-del.png" alt="⌘ Del" width="64" height="26" align="middle"> Remove the focused title from history in Recently Watched

The Movies list picker offers Trending Movies, Now Playing, Popular, Top Rated, and Upcoming. The Series picker offers Trending Series, Airing Today, On the Air, Popular, and Top Rated. Series lists exclude titles tagged News, Talk, or Game Show.

#### Details

<img src="Previews/Keycaps/command-t.png" alt="⌘ T" width="49" height="26" align="middle"> Open the YouTube trailer in Movie Details<br>
<img src="Previews/Keycaps/command-up.png" alt="⌘ ↑" width="51" height="26" align="middle"> <img src="Previews/Keycaps/command-down.png" alt="⌘ ↓" width="51" height="26" align="middle"> Change seasons in Series Details<br>
<img src="Previews/Keycaps/command-m.png" alt="⌘ M" width="53" height="26" align="middle"> Toggle the current episode’s watched mark

#### Sources

<img src="Previews/Keycaps/option-return.png" alt="⌥ Return" width="94" height="26" align="middle"> Copy the source URL<br>
<img src="Previews/Keycaps/command-return.png" alt="⌘ Return" width="90" height="26" align="middle"> Open in the alternate player<br>
<img src="Previews/Keycaps/command-r.png" alt="⌘ R" width="51" height="26" align="middle"> Reload sources<br>
<img src="Previews/Keycaps/command-shift-down.png" alt="⌘ ⇧ ↓" width="68" height="26" align="middle"> Download the selected source.

#### Window

<img src="Previews/Keycaps/command-plus.png" alt="⌘ +" width="49" height="26" align="middle"> Zoom in<br>
<img src="Previews/Keycaps/command-minus.png" alt="⌘ −" width="49" height="26" align="middle"> Zoom out<br>
<img src="Previews/Keycaps/command-0.png" alt="⌘ 0" width="48" height="26" align="middle"> Restore the default window size

## Artwork and playback

Popped uses catalog metadata for its default browse lists, title search, and episode details. Stream links come from the Stremio add-on you configure in Alfred. When configured, TMDB supplies additional browse lists and looks up poster artwork using the title’s IMDb ID and media type. Popped uses the catalog poster when TMDB is unavailable or has no usable match, and caches portrait artwork locally. Artwork credentials are used only for the matching API request and are excluded from results, cached images, and the package.

Movie details use a 2:3 TMDB poster tagged with no language and load the title logo separately. The lower poster gradually blurs and darkens behind the metadata while detected faces stay sharp and fades into a translucent tint sampled from the artwork. When TMDB has no eligible portrait, the title and metadata remain visible over Alfred’s glass. Movie detail artwork requires a TMDB API key or read token. The selected movie source row uses a color sampled from the poster. TMDB and IMDb scores appear beneath the runtime when available. When the catalog supplies a TMDB ID in search or full title metadata, Popped fetches the TMDB score and artwork in one request and checks that the result matches the IMDb title. Sources load independently of the artwork.

Series previews use the catalog’s episode still when available. If it cannot be loaded, Popped can use the matching TMDB still with your configured read token. Episodes without an available image show a placeholder.

This product uses the TMDB API but is not endorsed or certified by [TMDB](https://developer.themoviedb.org/docs/faq)
