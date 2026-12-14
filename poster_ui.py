"""Native Alfred UI Toolkit definition for the Popped browser."""

UI_PACKAGE = "Popped.alfredui"
SURFACE = {"light": "#0703160A", "dark": "#FFFFFF09"}
SELECTED = {"light": "#00000024", "dark": "#FFFFFF30"}
ARTWORK = {"light": "#EBE6F6", "dark": "#292339"}
CATEGORIES = (("movie", "Movies", "film"), ("series", "Series", "tv"),
              ("recent", "Recently Watched", "history"))
MOVIE_FEEDS = (("trending", "Trending Movies", "trending-up"),
               ("now_playing", "Now Playing", "circle-play"),
               ("popular", "Popular", "flame"),
               ("top_rated", "Top Rated", "star"),
               ("upcoming", "Upcoming", "calendar-days"))
SERIES_FEEDS = (("trending", "Trending Series", "trending-up"),
                ("airing_today", "Airing Today", "calendar-days"),
                ("on_the_air", "On the Air", "tv"),
                ("popular", "Popular", "flame"),
                ("top_rated", "Top Rated", "star"))
BROWSE_KEYS = "⌘L Search   ·   ⌘↑/⌘↓ Switch Media{lists}   ·   ⌘+ Zoom In   ·   ⌘− Zoom Out"
PICKER_SURFACE = {"light": "#00000012", "dark": "#FFFFFF16"}
PICKER_MENU_SURFACE = "#252525F2"
PICKER_ROW_HEIGHT = 42
CATEGORY_WIDTH = 210
SEASON_ICON_OPACITY = 1
WINDOW_CONTENT_INSETS = dict.fromkeys(("top", "left", "bottom", "right"), 18)
FOOTER_HEIGHT = 29
FOOTER_LEGEND_INSET = 8
EPISODE_SECONDARY_TEXT = "#FFFFFF68"
EPISODE_SYNOPSIS_LINES = 5


def view(layout, components, **props):
    return {"type": "view", "layout": layout, "components": components, **props}


def region(component, edge, size=None, **insets):
    position = {"region": edge}
    if size:
        position["size"] = size
    if insets:
        position["insets"] = insets
    return {**component, "constraints": position}


def inline(direction, components, spacing=8, **props):
    return view("inline", components, direction=direction, spacing=spacing, **props)


def label(identifier, text="", size=13, weight="regular", secondary=False, **props):
    return {"type": "label", "id": identifier, "text": text,
            "font": {"size": size, "weight": weight}, "textalign": "left",
            "colour": "secondaryLabelColor" if secondary else "labelColor",
            "linebreak": "truncatetail", **props}


def script(command, *args, background=False):
    return {"type": "script", "src": "run", "args": ["ui", command, *args], "async": background}


def session_script(command, *args, background=False):
    return script(command, "{var:session}", *args, background=background)


def request(scope, *args):
    return [session_script("begin", scope, *args), session_script("load", scope, *args, background=True)]


def list_tap(selected, previous):
    return session_script("list-selection-sound", selected, previous, background=True)


def track_list_selection(variable, selected):
    previous = f"{variable}BeforeChange"
    return [
        {"type": "json", "variables": {previous: "{var:" + variable + "}"}, "src": {}},
        {"type": "json", "variables": {variable: selected}, "src": {}},
        list_tap("{var:" + variable + "}", "{var:" + previous + "}"),
    ]


def event(trigger, action):
    return {"triggers": trigger, "action": action}


def shortcut(key, action):
    return {"shortcut": key, "action": action}


def tab_keys(action, backwards=False):
    forms = ("⇧⇥", "⇧\t", "\u0019") if backwards else ("⇥", "\t")
    return [shortcut(key, action) for key in forms]


def function(target, name):
    return {"type": "function", "src": target, "args": name}


def focus(target):
    if target in ("search", "category"):
        return session_script("browser-focus", target, "{var:gridIndex}")
    return {"type": "json", "src": {"update": {"ids": {target: {"focus": True}}}}}


def grid_focus():
    return session_script("grid-focus", "{var:gridCount}", "{var:gridIndex}")


def zoom_keys(action):
    return [
        shortcut("⌘-", action("-1")),
        *(shortcut(key, action("1")) for key in ("⌘+", "⌘=", "⌘⇧+", "⌘⇧=")),
        shortcut("⌘0", action("reset")),
    ]


def button(identifier, title, action, **props):
    return {"type": "button", "id": identifier, "text": title, **props,
            "events": [event("actioned", action)]}


def image(identifier, **props):
    return {"type": "imageview", "id": identifier, "resize": "fill",
            "background": ARTWORK, "cornerradius": 8, **props}


def dataview(identifier, root, height, *, row_insets=None, **props):
    cell_root = root
    if row_insets:
        # Keep the native row hit area and move the visible highlight away from the scroller.
        inset = {**root, "constraints": {"insets": row_insets}}
        cell_root = view("stack", [inset])
    return {
        "type": "dataview", "id": identifier, "data": {"type": "basic", "src": []},
        "cell": {"height": height, "root": cell_root,
                 "init": {f"{root['id']}.background": None},
                 "selected": {f"{root['id']}.background": SELECTED}},
        "behaviour": {"selection": {"allowempty": False}}, **props,
    }


def browse_request(direction="reset", mode="{var:category}"):
    page = "0" if direction in ("reset", "launch") else "{var:page}"
    return request("catalog", "{value:search.text}", mode, page, direction, "{var:zoom}")


def title_request():
    snapshot = {"titleCard": "{var:selectedCard}", "titleIndex": "{var:gridIndex}",
                "titlePreviousIndex": "{var:gridIndex}", "titleZoom": "{var:zoom}"}
    fields = tuple("{var:" + key + "}" for key in snapshot)
    return [{"type": "json", "variables": snapshot, "src": {}},
            *request("title", *fields), session_script("movie-artwork", *fields, background=True)]


def browse_zoom(direction):
    return request("zoom-catalog", "{value:search.text}", "{var:category}", "{var:page}",
                   direction, "{var:zoom}", "{var:gridIndex}")


def browse_category_step(direction):
    snapshot = {"type": "json", "variables": {"categoryBeforeStep": "{var:category}"}, "src": {}}
    return [focus("category"), snapshot,
            *request("cycle-category", "{value:search.text}", "{var:categoryBeforeStep}", direction, "{var:zoom}")]


def category_image(asset, selected=False):
    return {"type": "file", "src": f"{asset}{'-selected' if selected else ''}.svg", "size": {"width": 18}}


def picker_label(identifier, text="", **props):
    return view("stack", [
        label(identifier, text, size=13, weight="medium",
              constraints={"position": "centre", "stretch": "horizontal"}, **props),
    ])


def picker_trigger(control, wrapper, prefix, title, action, shortcuts, **props):
    chevrons = {"type": "imageview", "id": prefix + "Chevrons", "resize": "fit",
                "contenttintcolour": "secondaryLabelColor",
                "image": {"type": "symbol", "src": "chevron.up.chevron.down", "size": {"width": 11}}}
    icon = {"type": "imageview", "id": prefix + "Icon", "resize": "centre", "image": category_image("film")}
    if prefix == "season":
        chevrons.update(contenttintcolour="#FFFFFF", opacity=SEASON_ICON_OPACITY)
        icon.update(image=category_image("film-season"), opacity=SEASON_ICON_OPACITY)
    content = view("border", [
        region(icon, "left", {"width": 18}, left=16, right=8),
        region(picker_label(prefix + "Text", title, **({"colour": "#FFFFFF"} if prefix == "season" else {})), "centre"),
        region(chevrons, "right", {"width": 11}, left=9, right=15),
    ])
    return view("stack", [content, button(control, "", action, bordered=False, **props)],
                id=wrapper, background=PICKER_SURFACE, cornerradius=9, shortcuts=shortcuts)


def category_highlight(mode, stock_macos=False):
    ids = {}
    for value, _, asset in CATEGORIES:
        selected = value == mode
        ids[f"categoryRow-{value}"] = {"background": "#FFFFFF" if selected else None}
        ids[f"categoryLabel-{value}"] = {"colour": "#000000" if selected else
                                         ("{var:browseMenuText}" if stock_macos else "#F4F4F4")}
        icon = category_image(asset, selected)
        if stock_macos and not selected:
            icon["src"] = asset + "{var:categoryMenuIconSuffix}.svg"
        ids[f"categoryIcon-{value}"] = {"image": icon}
    ids[f"categoryPick-{mode}"] = {"focus": True}
    return ids


def category_action(ids):
    return {"type": "json", "src": {"update": {"ids": ids, "relayout": False}}}


def category_dropdown(stock_macos=False):
    dismiss = category_action({"categoryOverlay": {"hidden": True}, "category": {"focus": True}})
    rows = []
    for index, (mode, name, asset) in enumerate(CATEGORIES):
        activate = [list_tap(mode, "{var:activeCategoryChoice}"), dismiss, *browse_request("category", mode)]

        def move(target):
            choice = CATEGORIES[target][0]
            highlight = category_action(category_highlight(choice, stock_macos))
            highlight["variables"] = {"activeCategoryChoice": choice}
            return [highlight, list_tap(choice, mode)] if choice != mode else highlight

        previous = move(max(0, index - 1))
        following = move(min(len(CATEGORIES) - 1, index + 1))
        icon = {"type": "imageview", "id": f"categoryIcon-{mode}", "resize": "centre", "image": category_image(asset)}
        content = view("border", [
            region(icon, "left", {"width": 18}, left=11, right=8),
            region(picker_label(f"categoryLabel-{mode}", name, colour="#F4F4F4"), "centre", right=8),
        ])
        pick = button(f"categoryPick-{mode}", "", activate, bordered=False, accessibility={"label": name})
        rows.append(view("stack", [content, pick], id=f"categoryRow-{mode}", cornerradius=7,
                         constraints={"size": {"height": PICKER_ROW_HEIGHT}}, shortcuts=[
                             shortcut("↑", previous), shortcut("↓", following),
                             shortcut("↩", activate), shortcut("␣", activate),
                             *tab_keys(following), *tab_keys(previous, backwards=True),
                         ]))
    content = inline("vertical", rows, spacing=3, padding=5)
    panel = browse_menu("categoryMenu", content, "topright", 142, {"top": 47},
                        [shortcut("⎋", dismiss)])
    scrim = button("categoryDismiss", "", dismiss, bordered=False,
                   accessibility={"label": "Dismiss category menu"})
    return view("stack", [scrim, panel], id="categoryOverlay", hidden=True)


def browse_menu(identifier, content, position, height, insets, shortcuts):
    artwork = image(identifier + "Frost", resize="stretch", background=None, cornerradius=10)
    return view("stack", [artwork, content], id=identifier, cornerradius=10, cliptobounds=True,
                background="#35353BF2", border={"colour": "#FFFFFF26", "width": 1},
                constraints={"position": position, "size": {"width": CATEGORY_WIDTH, "height": height},
                             "insets": insets}, shortcuts=shortcuts)


def feed_rows(feeds):
    return [{"uid": key, "feed": key, "movieFeedLabel.text": title,
             "movieFeedIcon.image": category_image(asset)} for key, title, asset in feeds]


def movie_feed_dropdown():
    dismiss = grid_focus()
    outside = button("movieFeedDismiss", "", dismiss, bordered=False,
                     accessibility={"label": "Dismiss movie list"})
    select = request("movie-feed", "{value:movieFeedChoices.selected.feed}",
                     "{var:zoom}", "{var:category}", "{value:search.text}")
    icon = {"type": "imageview", "id": "movieFeedIcon", "resize": "centre"}
    row = view("border", [
        region(icon, "left", {"width": 18}, left=11, right=8),
        region(picker_label("movieFeedLabel", colour="#F4F4F4"), "centre", right=8),
    ], id="movieFeedRow", cornerradius=7)
    choices = dataview("movieFeedChoices", row, PICKER_ROW_HEIGHT, spacing=3,
                       behaviour={"selection": {"allowempty": False, "hover": True}},
                       autoadjustcontentinsets=False,
                       data={"type": "basic", "src": feed_rows(MOVIE_FEEDS)},
                       events=[event(["actioned", "clicked"], select),
                               event("changed", track_list_selection("activeFeedChoice", "{value:self.selected.feed}"))],
                       accessibility={"label": "Browse lists"})
    choices["cell"]["init"]["movieFeedLabel.colour"] = "#F4F4F4"
    choices["cell"]["selected"] = {"movieFeedRow.background": "#FFFFFF", "movieFeedLabel.colour": "#000000"}
    # Reserve room for Alfred's dataview scroller, then clip its gutter.
    choices["constraints"] = {"region": "left", "size": {"width": CATEGORY_WIDTH + 7}}
    panel = browse_menu("movieFeedMenu", view("border", [choices], padding=5), "topleft", 232,
                        {"top": 86, "left": 5},
                        [shortcut("↑", function("movieFeedChoices", "selectup")),
                         shortcut("↓", function("movieFeedChoices", "selectdown")),
                         shortcut("↩", select), shortcut("␣", select),
                         shortcut("⎋", dismiss), *tab_keys(dismiss), *tab_keys(dismiss, backwards=True)])
    return view("stack", [outside, panel], id="movieFeedOverlay", hidden=True)


def keyboard_actions(stock_macos=False):
    # Let AppKit continue serving its accessibility tree while the helper asks for the caret.
    return {
        "emptySearchRight": shortcut("→", focus("category")),
        "searchRight": shortcut("→", session_script("search-right", "{value:search.text}",
                                                     "{var:gridIndex}", background=True)),
        "feedChoices": {"movie": feed_rows(MOVIE_FEEDS), "series": feed_rows(SERIES_FEEDS)},
        "browseKeys": BROWSE_KEYS.format(lists=""),
        "browseKeysWithLists": BROWSE_KEYS.format(lists="   ·   ⌘K Lists"),
        "categorySelections": {mode: category_highlight(mode, stock_macos) for mode, _, _ in CATEGORIES},
    }


def poster_grid():
    grid = view("grid", [], id="posters", cols=6, rows=2)
    pointer = view("stack", [], id="posterPointer", hidden=True)
    status = label("posterStatus", "Popped couldn’t start. Check for a macOS alert, then reopen Popped.",
                   size=14, secondary=True, textalign="centre",
                   constraints={"position": "centre"})
    spinner_view = {"type": "webkitview", "id": "posterSpinnerContent",
               "constraints": {"size": {"width": 22, "height": 22}},
               "text": """<style>
                    html { color-scheme: light dark; }
                    body { margin: 0; display: grid; height: 100vh; place-items: center; overflow: hidden; }
                    span { width: 10px; height: 10px; border: 1.5px solid GrayText; border-right-color: transparent;
                           border-radius: 50%; animation: spin 0.7s linear infinite; }
                    @keyframes spin { to { transform: rotate(360deg); } }
                    @media (prefers-reduced-motion: reduce) { span { animation: none; } }
                    </style><span role="status" aria-label="Loading titles"></span>"""}
    spinner = view("stack", [spinner_view], id="posterSpinner", cornerradius=11, cliptobounds=True, hidden=True,
                   constraints={"position": "centre", "size": {"width": 22, "height": 22}})
    return view("stack", [grid, pointer, status, spinner], id="posterArea",
                shortcuts=[shortcut("↩", title_request()), *tab_keys(focus("search"))])


def history_controls():
    sheet = "historyConfirmation"
    close = {"type": "json", "src": {"sheet": {"close": sheet}}}

    def confirm(operation, title, description, button_text):
        change = session_script("history", operation, "", "{var:historyQuery}", "{var:page}",
                                "{var:zoom}", "{var:gridIndex}")
        return {"type": "json", "variables": {"historyQuery": "{value:search.text}"}, "src": {
            "sheet": {"id": sheet, "root": inline("vertical", [
                label("historyConfirmTitle", title, size=16, weight="semibold",
                      constraints={"size": {"width": 330, "height": 22}}),
                label("historyConfirmMessage", description, size=13, linebreak="wordwrap",
                      constraints={"size": {"width": 330, "height": 38}}),
                inline("horizontal", [
                    button("historyCancel", "Cancel", close, focus=True),
                    button("historyConfirm", button_text, [close, change]),
                ]),
            ], padding=18, spacing=10)},
        }}

    menu = [
        {"text": "Clear Recently Watched…", "action": confirm(
            "clear-recent", "Clear Recently Watched?", "Remove every title from your Recently Watched list.", "Clear List")},
        {"text": "Reset Watched Episode Marks…", "action": confirm(
            "clear-marks", "Reset Watched Episode Marks?", "Remove watched marks from all episodes.", "Reset Marks")},
    ]
    action = {"type": "json", "src": {"popupmenu": {"src": "manageHistory", "menu": menu}}}
    return button("manageHistory", "Manage History", action)


def browser(stock_macos=False):
    search = {
        "type": "textfield", "id": "search", "focus": True, "font": {"size": 17},
        "bordered": False, "focusring": False, "placeholder": "",
        "background": None, "textinsets": {"horizontal": 0, "vertical": 5},
        "accessibility": {"label": "Search titles"},
        "events": [event("changed", [session_script("browser-focus", "search", "{var:gridIndex}", "editing"),
                                      *browse_request()])],
    }
    loupe = {"type": "imageview", "id": "searchIcon", "resize": "centre",
             "image": {"type": "file", "src": "search.png", "size": {"width": 21}}}
    search_contents = view("border", [
        region(loupe, "left", {"width": 27}),
        region(view("stack", [search], id="rightBoundary"), "centre", left=10),
    ], id="searchContents", constraints={"insets": {"left": 7, "right": 7}})
    searchbar = view("stack", [search_contents], id="searchbar",
        shortcuts=[shortcut("↓", grid_focus()), *tab_keys(focus("category"))])
    picker_args = ("{var:category}", "{value:search.text}", "{var:zoom}", "{var:gridIndex}", "{var:cards}")
    open_category = session_script("category-open", *picker_args)
    category_group = picker_trigger("category", "categoryGroup", "category", "Movies", open_category, [
        shortcut("↩", open_category), shortcut("␣", open_category),
        shortcut("↓", grid_focus()), *tab_keys(grid_focus()),
        shortcut("←", focus("search")), shortcut("⎋", focus("search")),
        *tab_keys(focus("search"), backwards=True),
    ], accessibility={"label": "Browse category, Movies"}, tooltip="Open category menu. Cycle categories with ⌘↑ or ⌘↓.")
    toolbar = view("border", [
        region(searchbar, "centre"),
        region(category_group, "right", {"width": CATEGORY_WIDTH}, left=14),
    ])
    feed_menu = session_script("movie-feed-open", *picker_args)
    feed_picker = button("movieFeedPicker", "", feed_menu, bordered=False, hidden=True,
                         image={"type": "symbol", "src": "chevron.down", "size": {"width": 12}},
                         constraints={"size": {"width": 22, "height": 22}},
                         accessibility={"label": "Choose a list"}, tooltip="Choose a list (⌘K)")
    section_heading = view("border", [
        region(label("section", "Trending Movies", size=21, weight="semibold"), "left"),
        region(feed_picker, "right", {"width": 22}),
    ], id="sectionHeading")
    section = view("border", [
        region(section_heading, "left", {"width": 195}, top=3, left=7),
        region(view("border", [
            region(label("posterCaption", size=13, secondary=True), "left", {"width": 1}),
            region(label("posterCaptionDetail", size=13, secondary=True, opacity=0.48), "centre", left=6),
        ], id="posterCaptionGroup"), "centre", top=10, left=14, right=12),
        region(label("range", size=12, secondary=True, textalign="right"), "right", top=8),
    ])
    top = view("border", [
        region(toolbar, "top", {"height": 42}),
        region(section, "bottom", {"height": 31}, top=8),
    ])
    paging = inline("horizontal", [
        button("previous", "⌘← Previous Page", browse_request("previous"), enabled=False,
               tooltip="Previous page (⌘←)", accessibility={"label": "Previous page"}),
        button("next", "⌘→ Next Page", browse_request("next"), enabled=False,
               tooltip="Next page (⌘→)", accessibility={"label": "Next page"}),
    ], id="paging", spacing=5)
    legend = label("browseKeys", BROWSE_KEYS.format(lists=""), size=12, opacity=0.80,
                   constraints={"position": "centre", "stretch": "horizontal"})
    standard_footer = view("stack", [legend], id="standardBrowseFooter",
                           constraints={"insets": {"left": FOOTER_LEGEND_INSET}})
    history_footer = view("border", [region(history_controls(), "left", right=5),
                                    region(view("stack", [{**legend, "id": "historyBrowseKeys"}]), "centre", left=8)],
                          id="historyBrowseFooter", hidden=True)
    footer = view("border", [region(view("stack", [standard_footer, history_footer]), "centre"),
                             region(paging, "right")])
    keys = [shortcut("⌘L", focus("search")), shortcut("⌘F", focus("search")), shortcut("⌘K", feed_menu),
            shortcut("⌘↑", browse_category_step("-1")), shortcut("⌘↓", browse_category_step("1")),
            shortcut("⌘←", browse_request("previous")),
            shortcut("⌘→", browse_request("next")), *zoom_keys(browse_zoom)]
    content = view("border", [
        region(top, "top", {"height": 84}),
        region(poster_grid(), "centre", top=8, bottom=7),
        region(footer, "bottom", {"height": FOOTER_HEIGHT}),
    ])
    return view("stack", [content, category_dropdown(stock_macos), movie_feed_dropdown()], id="browser",
                constraints={"insets": WINDOW_CONTENT_INSETS}, shortcuts=keys)


def season_picker(focus_episodes):
    open_menu = session_script("season-menu", "{var:seasons}", "{var:seasonNumber}", "{var:zoom}",
                               "{var:episodeStillPath}", "{var:detailLayer}")
    dismiss = session_script("series-focus", "season", "{var:detailMode}", "{var:detailLayer}")
    select = [focus_episodes, *request("season", "{var:card}", "{value:seasonChoices.selected.number}",
                                      "{var:seasonNumber}")]
    trigger = picker_trigger("season", "seasonControl", "season", "Season", open_menu, [
        shortcut("↩", open_menu), shortcut("␣", open_menu),
        shortcut("↓", focus_episodes), shortcut("←", focus_episodes), shortcut("↑", focus_episodes),
        *tab_keys(focus_episodes), *tab_keys(focus_episodes, backwards=True),
    ], enabled=False, accessibility={"label": "Select season"}, tooltip="Select season")
    season_icon = category_image("film-season")
    icon = {"type": "imageview", "id": "seasonChoiceIcon", "resize": "centre",
            "image": season_icon, "opacity": SEASON_ICON_OPACITY}
    choice = view("border", [
        region(icon, "left", {"width": 18}, left=11, right=8),
        region(picker_label("seasonChoiceText", colour="#FFFFFF"), "centre", right=8),
    ], id="seasonChoice", cornerradius=7)
    choices = dataview("seasonChoices", choice, PICKER_ROW_HEIGHT, spacing=3,
                       events=[event("actioned", select),
                               event("changed", track_list_selection("activeSeasonChoice", "{value:self.selected.number}"))],
                       accessibility={"label": "Available seasons"})
    choices["cell"]["init"].update({"seasonChoiceText.colour": "#FFFFFF",
                                    "seasonChoiceIcon.image": season_icon})
    choices["cell"]["selected"] = {"seasonChoice.background": "#292B2B55"}
    choices["constraints"] = {"region": "left", "size": {"width": 202}}
    # The native data view reserves 17 points for its vertical scrollbar.
    # Clip that strip while keeping the full row and its scrolling behavior.
    choices_clip = view("border", [choices], cliptobounds=True,
                        constraints={"insets": dict.fromkeys(("top", "left", "bottom", "right"), 5)})
    menu_frost = {"type": "imageview", "id": "seasonMenuFrost", "resize": "fit", "cornerradius": 9,
                  "background": "#696863"}
    panel = view("stack", [menu_frost, choices_clip], id="seasonMenu", cornerradius=10,
                 cliptobounds=True,
                 constraints={"position": "topright", "size": {"width": 195, "height": 97},
                              "insets": {"top": 55}},
                 shortcuts=[shortcut("↑", function("seasonChoices", "selectup")),
                            shortcut("↓", function("seasonChoices", "selectdown")),
                            shortcut("↩", select), shortcut("␣", select),
                            *tab_keys(dismiss), *tab_keys(dismiss, backwards=True)])
    outside = button("seasonDismiss", "", dismiss, bordered=False,
                     accessibility={"label": "Dismiss season menu"})
    return trigger, view("stack", [outside, panel], id="seasonOverlay", hidden=True)


def season_step(direction):
    snapshot = {"type": "json", "variables": {"seasonBeforeStep": "{var:seasonCycleNumber}"}, "src": {}}
    return [snapshot, *request("cycle-season", "{var:card}", "{var:seasons}", "{var:seasonBeforeStep}", direction)]


def detail():
    activate = session_script("play", "{value:streams.selected.play}")
    copy = session_script("copy", "{value:streams.selected.copy}")
    download = [
        session_script("download-start", "{value:streams.selected.copy}", "{value:streams.selected.sourceUID}"),
        session_script("download", "{value:streams.selected.copy}", "{value:streams.selected.streamFilename.text}",
                       "{var:downloadJob}", background=True),
    ]
    toggle_download = [
        session_script("download-toggle", "{value:streams.selected.copy}", "{value:streams.selected.sourceUID}"),
        download[1],
    ]
    alternate = session_script("alternate", "{value:streams.selected.alternate}")
    back = session_script("back", "{var:gridCount}", "{var:gridIndex}", "{var:detailMode}", "{var:detailLayer}",
                          "{var:seasonOpen}")
    mark = session_script("mark", "{var:requestedEpisode}", "{var:card}", "{var:seasonNumber}")
    mark_season = session_script("mark-season", "{var:requestedEpisode}", "{var:card}", "{var:seasonNumber}")
    selected_episode = ("{var:card}", "{value:episodes.selected.entry}")
    episode_request = [
        session_script("begin", "episode", *selected_episode, "{var:requestedEpisode}"),
        session_script("load", "episode", *selected_episode, background=True),
    ]
    open_streams = request("open-streams", *selected_episode)
    focus_season = session_script("series-focus", "season", "{var:detailMode}", "{var:detailLayer}")
    focus_episodes = session_script("series-focus", "episodes", "{var:detailMode}", "{var:detailLayer}")
    episode_up = session_script("episode-up", "{value:episodes.selected.first}")
    episode_labels = view("border", [
        region(label("episodeName", size=14, weight="semibold"), "top", {"height": 20}, right=13, left=1),
        region(label("episodeNumber", size=11, secondary=True), "centre", left=1),
    ], padding=9)
    episode_mark = image("episodeMark", resize="centre", background=None, hidden=True,
                         image={"type": "file", "src": "episode-watched.svg", "size": {"width": 13, "height": 13}},
                         constraints={"position": "topright", "size": {"width": 13, "height": 13},
                                      "insets": {"top": 6, "right": 6}},
                         accessibility={"label": "Watched"})
    episode_frost = {"type": "imageview", "id": "episodeFrost", "resize": "stretch", "opacity": 0}
    episode_cell = view("stack", [episode_frost, episode_labels, episode_mark], id="episodeCell",
                        cornerradius=8, cliptobounds=True)
    episodes = dataview("episodes", episode_cell, 53, row_insets={"right": 8}, spacing=3, placeholder="Loading episodes…",
                        events=[event("changed", episode_request), event("actioned", open_streams)],
                        menu=[{"text": "Toggle Watched", "action": mark},
                              {"text": "Mark Season as Watched", "action": mark_season}],
                        accessibility={"label": "Episodes in this season"})
    episodes["cell"]["init"].update({"episodeFrost.opacity": 0, "episodeFrost.image": None,
                                      "episodeMark.hidden": True})
    episodes["cell"]["selected"]["episodeCell.background"] = {"light": "#00000013", "dark": "#FFFFFF10"}
    episodes["cell"]["selected"]["episodeFrost.opacity"] = 1
    episode_keys = view("stack", [episodes], shortcuts=[
        shortcut("↑", episode_up), shortcut("↓", function("episodes", "selectdown")),
        shortcut("←", back), shortcut("→", {"type": "json", "src": {}}),
        *tab_keys(focus_season, backwards=True),
        shortcut("↩", open_streams), shortcut("␣", open_streams), *tab_keys(focus_season),
    ])
    season_control, season_overlay = season_picker(focus_episodes)
    episode_pane = view("border", [
        region(label("seasonSummary", size=11, secondary=True), "top", {"height": 24}, left=5, bottom=5),
        region(episode_keys, "centre"),
    ], id="episodePane")

    series_identity = view("border", [
        region(view("stack", [
            {"type": "imageview", "id": "seriesPreviewLogo", "resize": "fit", "hidden": True,
             "constraints": {"position": "bottomleft", "size": {"width": 220, "height": 65}}},
            label("seriesPreviewName", size=25, weight="semibold", colour="#FFFFFF", hidden=True,
                  constraints={"position": "bottomleft", "stretch": "horizontal"}),
        ]), "top", {"height": 65}),
        region(view("border", [
            region(label("seriesPreviewFacts", size=13, colour="#FFFFFFDC"), "left", {"width": 240}, right=8),
            region(view("stack", [view("stack", [
                label("seriesPreviewRating", size=9, weight="semibold", colour="#FFFFFFDC", textalign="centre"),
            ], id="seriesPreviewRatingBadge", hidden=True, cornerradius=2,
                border={"width": 1, "colour": "#FFFFFFB5"},
                constraints={"position": "left", "size": {"width": 36, "height": 12}})]), "centre"),
        ]), "centre", top=16),
    ], constraints={"position": "bottomleft", "size": {"width": 350, "height": 98},
                    "insets": {"left": 30, "bottom": 16}})
    episode_hero = view("stack", [
        image("episodeThumb", resize="centre", cornerradius=0, background="#181B1F",
              contenttintcolour="secondaryLabelColor",
              image={"type": "symbol", "src": "play.rectangle", "size": {"width": 54}}),
        image("seriesPreviewWash", resize="stretch", cornerradius=0, background=None),
        series_identity,
    ], id="episodeHero", cliptobounds=True)
    release_card = view("border", [
        region(inline("vertical", [
            label("episodeReleaseLabel", "RELEASED", size=10, weight="semibold", colour="#FFFFFF80",
                  textalign="centre", constraints={"size": {"height": 14}}),
            label("episodeReleaseMonth", size=24, weight="light", colour="#FFFFFF", textalign="centre",
                  constraints={"size": {"height": 29}}),
            label("episodeReleaseDay", size=36, weight="regular", colour="#FFFFFF", textalign="centre",
                  constraints={"size": {"height": 39}}),
        ], id="episodeReleaseDate", spacing=2), "top", {"height": 86}, top=15),
        region(view("stack", [
            view("stack", [], background="#FFFFFF14",
                 constraints={"position": "top", "stretch": "horizontal", "size": {"height": 1}}),
            inline("horizontal", [
                image("episodeRuntimeClock", resize="centre", background=None,
                      image={"type": "file", "src": "clock.svg", "size": {"width": 16}},
                      constraints={"size": {"width": 16, "height": 16}}),
                label("episodeRuntime", size=14, colour="#FFFFFF", constraints={"size": {"width": 44}}),
            ], spacing=7, constraints={"position": "centre"}),
        ], id="episodeRuntimeRow", hidden=True), "bottom", {"height": 54}),
    ], id="episodeReleaseCard", cornerradius=12, background="#00000058")
    episode_details = view("stack", [
        view("stack", [
                view("border", [
                    region(view("border", [
                        region(label("episodePreviewFacts", size=11, colour=EPISODE_SECONDARY_TEXT),
                               "top", {"height": 16}),
                        region(label("episodePreviewTitle", "Select an episode", size=22, colour="#FFFFFF"),
                               "centre"),
                    ]), "top", {"height": 46}),
                    region(view("border", [
                        region(view("stack", [
                            label("seriesCastPrefix", "Starring", size=12, colour=EPISODE_SECONDARY_TEXT,
                                  constraints={"position": "topleft", "stretch": "horizontal"}),
                        ]), "left", {"width": 47}, right=4),
                        region(label("seriesPreviewCast", size=12, colour="#FFFFFFDD", linebreak="wordwrap"),
                               "centre"),
                    ], id="seriesCastLine", hidden=True), "bottom", {"height": 35}, top=5),
                    region(inline("vertical", [
                        label(f"episodeSynopsisLine{i}", size=13, colour="#FFFFFFDD",
                              constraints={"size": {"height": 16}})
                        for i in range(EPISODE_SYNOPSIS_LINES)
                    ], spacing=0, id="episodePreviewSummary"), "centre", top=8),
                ], id="episodePreviewCopy",
                    constraints={"position": "left", "stretch": "vertical", "size": {"width": 320}}),
            image("seriesStudioLogo", resize="fit", cornerradius=0, background=None, opacity=0.40, hidden=True,
                  constraints={"position": "topright", "size": {"width": 76, "height": 34},
                               "insets": {"right": 28, "top": 19}}),
        ], constraints={"insets": {"top": 20, "right": 22,
                                   "bottom": FOOTER_HEIGHT + WINDOW_CONTENT_INSETS["bottom"] - 19}}),
        view("stack", [
            label("seasonShortcutHint", "⌘↑ / ⌘↓ Change season", size=12, colour="#FFFFFFA6", textalign="right",
                  constraints={"position": "centre", "stretch": "horizontal"}),
        ], constraints={"position": "bottom", "stretch": "horizontal", "size": {"height": FOOTER_HEIGHT},
                        "insets": {"left": 20, "right": WINDOW_CONTENT_INSETS["right"] + FOOTER_LEGEND_INSET,
                                   "bottom": WINDOW_CONTENT_INSETS["bottom"]}}),
    ])
    episode_preview = view("border", [
        region(episode_hero, "top", {"height": 356}),
        region(view("border", [
            region(release_card, "left", {"width": 125}, left=16, right=32, top=16, bottom=16),
            region(episode_details, "centre"),
        ]), "centre"),
    ], id="episodePreview", hidden=True, cliptobounds=True)

    stream_metadata = view("stack", [
        {"type": "imageview", "id": "streamMetadataArtwork", "resize": "fit",
         "constraints": {"position": "left", "size": {"width": 390, "height": 17}}},
    ])

    quality_line = view("stack", [
        label("streamName", size=13, weight="semibold"),
        {"type": "imageview", "id": "streamQualityArtwork", "resize": "fit", "opacity": 0,
         "constraints": {"position": "left", "size": {"width": 342, "height": 20}}},
    ], id="streamQuality")
    stream_labels = view("border", [
        region(quality_line, "top", {"height": 20}),
        region(view("border", [
            region(label("streamFilename", size=9, opacity=0.56, linebreak="truncatemiddle"),
                   "top", {"height": 12}, top=1, right=74),
            region(stream_metadata, "centre", top=3),
        ]), "centre"),
    ], id="streamLabels", padding=14)
    stream_accent = view("stack", [], id="streamAccent", cornerradius=7, opacity=0)
    download_fill = image("streamDownloadFill", resize="stretch", background=None, cornerradius=7)
    download_track = view("stack", [], id="streamDownloadTrack", background="#FFFFFF0C", cornerradius=7, opacity=0)
    download_state = label("streamDownloadState", size=19, weight="light", colour="#2BF170", textalign="right",
                           constraints={"position": "bottomright", "size": {"width": 122, "height": 23},
                                        "insets": {"right": 10, "bottom": 5}})
    stream_download = button("streamDownloadButton", "", toggle_download, bordered=True, bordershape="circle",
                             effect="glass", hidden=True, focusring=False,
                             tooltip="Download to Downloads",
                             accessibility={"label": "Download to Downloads"},
                             image={"type": "file", "src": "source-download.svg", "size": {"width": 20, "height": 20}},
                             constraints={"position": "right", "size": {"width": 28, "height": 28},
                                          "insets": {"right": 54}})
    stream_play = image("streamPlayIndicator", resize="fit", opacity=0, background=None, cornerradius=0,
                        image={"type": "file", "src": "source-play.svg", "size": {"width": 16}},
                        constraints={"position": "right", "size": {"width": 16, "height": 18}, "insets": {"right": 28}})
    stream_cell = view("stack", [download_track, stream_accent, download_fill, stream_labels, download_state,
                                 stream_download, stream_play],
                       id="streamCell")
    streams = dataview("streams", stream_cell, 84, row_insets={"top": 3, "right": 11}, spacing=2,
                       placeholder="Loading streams…",
                       menu=[{"text": "Play", "action": activate},
                             {"text": "Download to Downloads", "action": download},
                             {"text": "Copy URL", "action": copy}],
                       events=[event("actioned", activate),
                               event("changed", track_list_selection("activeSourceUID", "{value:self.selected.sourceUID}"))],
                       accessibility={"label": "Stream sources"})
    streams["cell"]["init"] = {"streamAccent.opacity": 0, "streamAccent.background": SELECTED,
                               "streamPlayIndicator.opacity": 0, "streamDownloadFill.image": None,
                               "streamDownloadTrack.opacity": 0, "streamDownloadState.text": "",
                               "streamDownloadState.opacity": 1, "streamDownloadButton.hidden": True,
                               "streamDownloadButton.image": stream_download["image"],
                               "streamDownloadButton.tooltip": stream_download["tooltip"],
                               "streamDownloadButton.accessibility": stream_download["accessibility"]}
    streams["cell"]["selected"] = {"streamAccent.opacity": 1, "streamPlayIndicator.opacity": 1,
                                   "streamDownloadButton.hidden": False}
    stream_keys = view("stack", [streams], shortcuts=[
        shortcut("↑", function("streams", "selectup")), shortcut("↓", function("streams", "selectdown")),
        shortcut("←", back), shortcut("↩", activate), shortcut("⌘⇧↓", download),
    ])
    refresh = request("streams", "{var:card}", "{var:requestedEpisode}", "{var:detailLayer}")
    stream_panel = view("border", [
        region(stream_keys, "centre"),
        region(label("status", secondary=True, size=12, linebreak="wordwrap", hidden=True), "bottom", {"height": 1}),
    ], id="streamPanel", constraints={"insets": {"top": 14, "left": 14, "bottom": 14, "right": 11}},
        shortcuts=[shortcut("⌥↩", copy), shortcut("⌘↩", alternate), shortcut("⌘R", refresh)])
    detail_content = view("stack", [stream_panel, episode_preview], id="detailContent", cliptobounds=True)
    season_control.update({"hidden": True, "background": "#17181D90", "constraints": {
        "position": "topright", "size": {"width": 195, "height": 42}, "insets": {"top": 18, "right": 18},
    }})
    source_season_hint = label("sourceSeasonShortcutHint", "⌘↑ / ⌘↓ Change season", size=12,
                               colour="#FFFFFFA6", hidden=True, constraints={
                                   "position": "topleft", "size": {"width": 186, "height": 17},
                                   "insets": {"top": 27, "left": 29},
                               })
    right = view("stack", [detail_content, source_season_hint, season_control], id="detailRight", cliptobounds=True)

    movie_header = view("border", [
        region(view("stack", [
            label("movieTitle", size=34, weight="bold", colour="#FFFFFF", textalign="centre", linebreak="wordwrap",
                  constraints={"position": "bottom", "stretch": "horizontal"}),
            {"type": "imageview", "id": "movieLogo", "resize": "fit", "hidden": True,
             "constraints": {"position": "bottom", "size": {"width": 311, "height": 106}}},
        ]), "top", {"height": 106}),
        region(label("movieFacts", size=13, colour="#D1D9D7", textalign="centre"), "bottom", {"height": 20}),
    ])
    movie_rating_badges = view("stack", [
        label("tmdbScore", size=11, weight="semibold", colour="#87DDF0", textalign="centre",
              background="#FFFFFF18", cornerradius=5, hidden=True),
        label("imdbScore", size=11, weight="semibold", colour="#FFD879", textalign="centre",
              background="#FFFFFF18", cornerradius=5, hidden=True),
    ], id="movieRatings", hidden=True, constraints={"position": "top", "insets": {"top": 8},
                                                      "size": {"width": 1, "height": 24}})
    movie_identity = view("stack", [
        view("border", [
            region(movie_header, "top", {"height": 140}),
            region(view("stack", [movie_rating_badges]), "centre"),
        ], id="movieHeader", constraints={"position": "top", "stretch": "horizontal", "size": {"height": 140}}),
        label("movieSummary", size=13, colour="#EEF2F1", opacity=0.8, textalign="centre", linebreak="wordwrap",
              constraints={"position": "bottom", "stretch": "horizontal", "size": {"height": 48}}),
    ], id="movieIdentity", hidden=True, constraints={
        "position": "bottom", "stretch": "horizontal", "size": {"height": 196},
        "insets": {"left": 40, "right": 40, "bottom": 52},
    })
    movie_panel = view("stack", [
        {"type": "imageview", "id": "moviePoster", "resize": "fit",
         "constraints": {"position": "top", "stretch": "horizontal", "size": {"height": 600}}},
        movie_identity,
    ], id="moviePanel", hidden=True, background="#1B22243A", cliptobounds=True)
    movie_surface = view("stack", [], id="movieSurface", hidden=True, background="#1B222440",
                         cornerradius=20, cliptobounds=True)
    back_icon = {"type": "imageview", "id": "backIcon", "resize": "centre",
                 "image": {"type": "file", "src": "back-chevron.svg", "size": {"width": 10}}}
    back_frost = image("detailBackFrost", resize="stretch", background=None, cornerradius=9)
    back_button = view("stack", [back_frost, back_icon], id="detailBack", focusable=False, vetomovablebybackground=True,
                       background=PICKER_SURFACE, cornerradius=9, events=[event("mousedown", back)],
                       accessibility={"label": "Back to poster grid"}, tooltip="Return to the poster grid")
    back_button["constraints"] = {"position": "topleft", "size": {"width": 42, "height": 42}, "insets": {"top": 8}}
    series_navigation = view("stack", [episode_pane], id="seriesNavigation", hidden=True, cliptobounds=True)
    rail = {"type": "webkitview", "id": "liveEpisodeRail", "hidden": True,
            "events": [event("changed", [
                session_script("episode-rail-begin", "{value:liveEpisodeRail.src}", "{var:card}",
                               "{var:requestedEpisode}", "{var:seasonNumber}", "{var:gridCount}",
                               "{var:gridIndex}", "{var:detailLayer}", "{var:seriesOpening}"),
                session_script("episode-rail-load", "{value:liveEpisodeRail.src}", "{var:card}",
                               "{var:requestedEpisode}", "{var:seasonNumber}", background=True),
            ])]}
    sidebar = view("stack", [movie_panel, series_navigation, rail], id="detailSidebar", cliptobounds=True)
    body = view("border", [
        region(sidebar, "left", {"width": 214}, right=17),
        region(right, "centre"),
    ], id="detailBody", constraints={"insets": WINDOW_CONTENT_INSETS})
    season_overlay["constraints"] = {"insets": WINDOW_CONTENT_INSETS}
    return view("stack", [movie_surface, body, back_button, season_overlay], id="detail", hidden=True, background="#343435", appearance="dark",
        shortcuts=[shortcut("⌘M", mark),
                   shortcut("⌘L", session_script("back-to-search", "{var:gridCount}", "{var:gridIndex}")),
                   shortcut("⌘T", session_script("movie-trailer", "{var:card}", background=True)),
                   shortcut("⌘↑", season_step("-1")), shortcut("⌘↓", season_step("1")),
                   *zoom_keys(lambda step: session_script("zoom-detail", "{var:zoom}", step,
                                                         "{var:cards}", "{var:gridIndex}", "{var:detailMode}",
                                                         "{var:seasons}", "{var:movieLogoAspect}",
                                                         "{var:episodeStillPath}", "{var:seasonOpen}",
                                                         "{var:episodeCount}", "{var:requestedEpisode}", "{var:card}",
                                                         "{var:detailLayer}", "{var:activeSeasonChoice}",
                                                         "{var:category}", "{value:search.text}"))])


def ui_definition(bundle, stock_macos=False):
    return {
        "bundleid": bundle,
        "variablesconfig": {
            "query": {"src": "args[0]", "default": ""},
            **{name: {"src": "variable", "scriptenv": True}
               for name in ("alfred_workflow_data", "alfred_workflow_cache",
                            "addon_manifest", "media_player", "alternate_player", "tmdb_read_token", "search_icon",
                            "default_media_type", "selection_sound", "nuvio_repository", "nuvio_provider_ids",
                            "nuvio_hosts", "nuvio_real_debrid_key")},
        },
        "window": {
            "title": "Popped", "size": {"width": 936, "height": 590}, "padding": 0,
            "blur": True, "borderless": True, "cornerradius": 20, "titlebarappearstransparent": True,
            "movablebybackground": True,
            "root": view("stack", [browser(stock_macos), detail()], id="root", background=None,
                         events=[event("preload", script("init", "{var:query}")),
                                 event("launched", [
                                     *browse_request("launch"),
                                     session_script("launch-poster-fetch", background=True),
                                     session_script("launch-maintenance", background=True),
                                 ])]),
        },
    }


RUN_SCRIPT = '''#!/bin/zsh -f
exec "${0:A:h}/../popped" "$@"
'''
