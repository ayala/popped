![Popped showing a movie poster next to its source list](Previews/movie-sources.webp) <!-- GitHub preview -->

# Popped for Alfred 6

Popped is a **keyboard-first movie and TV browser for Alfred 6**. Browse posters, pick an episode, and open a stream in your preferred player. Popped supports [Stremio-compatible add-ons](https://stremio.zendesk.com/hc/en-us/articles/115003378251-What-is-Stremio) and [native Nuvio plugins](https://nuvio.wiki/integrations/plugins).

## Install and configure

1. Download [**Popped.alfredworkflow**](https://github.com/ayala/popped/releases/latest/download/Popped.alfredworkflow) and open it to install Popped in Alfred. It requires Alfred 6 with Powerpack on macOS 13 or later and runs on Apple silicon and Intel Macs.
2. In **Alfred → Workflows → Popped → Configure Workflow**, enter your key or read access token in the required **TMDB API Key** field. TMDB supplies textless portraits for Details and browse lists like Now Playing, Popular, and Top Rated. [TMDB API settings](https://www.themoviedb.org/settings/api)
3. For playback, enter your configured add-on URL in **Stremio Add-on Manifest**. The same link works if you got it from Nuvio’s Add-ons section. Use an add-on that provides direct HTTP(S) links to titles you have access to. Alfred saves configured values in its workflow preferences, so keep those settings private.
4. Type **popped** in Alfred and press **Return**. The default player is IINA and the alternate is VLC. Configure either with its app name or an absolute path to its `.app`.
5. **Start In** in Alfred’s workflow configuration selects Movies or Series at launch. Movies is the default. A `movie:` or `series:` search prefix overrides it for that launch.
6. To use the kernel icon in the search field, set **Search field icon** to **Kernel**.

Popped 1.0 has a new workflow identifier. If you’re switching from an earlier build, copy your configuration to the new workflow and disable the earlier one so Alfred only shows one Popped result. Watch history stays with the earlier workflow’s data folder.

### Optional native Nuvio plugins

If you use native plugins, enter the plugin repository URL in **Nuvio Repository**. **Nuvio Provider IDs** lets you pick providers, and **Nuvio Provider Hosts** is for any additional HTTPS hosts they need. The All-in-One Torrentio plugin can use the **Real-Debrid API Key** field.

You can configure an add-on and a native plugin together. Their playable links appear in the same Sources list with provider labels.

## Use

- In Alfred, type **popped** and press **Return**. Search within Movies, Series, or Recently Watched using the category picker. Clear the search to browse the current category. You can also launch a search with **popped Charade**.
- Hover over a poster or move to it with the arrow keys to read its title and year beside the browse heading.
- Select a poster and press **Return** or click it. Movie sources appear alongside the artwork. In a series, open an episode to see its sources.
- Select a source to reveal its Play and Download buttons. Downloads go to the Downloads folder. The row shows progress and the Download button becomes Cancel while it runs.
- Recently Watched tracks the last 30 titles handed off to a player and remembers the most recently opened episode per series. Right-click a poster or press **Command–Delete** while it’s focused to remove it. Use **Manage History** to clear the list or reset episode marks. Right-click an episode to toggle its watched mark or mark the whole season watched.

![Popped browsing Popular Movies in the poster grid](Previews/popular-movies.webp) <!-- GitHub preview -->

### Keyboard controls

#### Browse

<kbd>⌘ L</kbd> Focus search from anywhere<br>
<kbd>⌘ F</kbd> Focus search from the poster grid<br>
<kbd>⌘ ↑</kbd> <kbd>⌘ ↓</kbd> Switch between Movies, Series, and Recently Watched<br>
<kbd>⌘ K</kbd> Open the Movies or Series list picker when a TMDB key is configured<br>
<kbd>⌘ ←</kbd> <kbd>⌘ →</kbd> Go to the previous or next page<br>
<kbd>⌘ Del</kbd> Remove the focused title from history in Recently Watched

The Movies list picker offers Trending Movies, Now Playing, Popular, Top Rated, and Upcoming. The Series picker offers Trending Series, Airing Today, On the Air, Popular, and Top Rated. Series lists exclude titles tagged News, Talk, or Game Show.

#### Details

<kbd>⌘ T</kbd> Open the YouTube trailer in Movie Details<br>
<kbd>⌘ ↑</kbd> <kbd>⌘ ↓</kbd> Change seasons in Series Details<br>
<kbd>⌘ M</kbd> Toggle the current episode’s watched mark

#### Sources

<kbd>⌥ Return</kbd> Copy the source URL<br>
<kbd>⌘ Return</kbd> Open in the alternate player<br>
<kbd>⌘ R</kbd> Reload sources<br>
<kbd>⌘ ⇧ ↓</kbd> Download the selected source.

#### Window

Popped starts at the largest zoom step that fits your screen and remembers your last size.

<kbd>⌘ +</kbd> or <kbd>⌘ =</kbd> Zoom in<br>
<kbd>⌘ −</kbd> Zoom out<br>
<kbd>⌘ 0</kbd> Restore the largest zoom step

## Artwork and playback

Popped uses Cinemeta for its default browse lists, title search, and episode details. When configured, TMDB supplies additional browse lists and looks up poster artwork using the title’s IMDb ID and media type. Popped uses Cinemeta’s poster when TMDB is unavailable or has no usable match, and caches portrait artwork locally. Artwork credentials are used only for the matching API request and are excluded from results, cached images, and the package.

Movie details use a 2:3 TMDB poster tagged with no language and load the title logo separately. The lower poster gradually blurs and darkens behind the metadata while detected faces stay sharp and fades into a translucent tint sampled from the artwork. When TMDB has no eligible portrait, the title and metadata remain visible over Alfred’s glass. Movie detail artwork requires a TMDB API key or read token. The selected movie source row uses a color sampled from the poster. TMDB and IMDb scores appear beneath the runtime when available. When Cinemeta supplies a TMDB ID in search or full title metadata, Popped fetches the TMDB score and artwork in one request and checks that the result matches the IMDb title. Sources load independently of the artwork.

Series previews use Cinemeta’s episode still when available. If it cannot be loaded, Popped can use the matching TMDB still with your configured read token. Episodes without an available image show a placeholder.

This product uses the TMDB API but is not endorsed or certified by [TMDB](https://developer.themoviedb.org/docs/faq)
