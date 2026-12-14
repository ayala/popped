const categories = {movie: ['Movies', 'film.svg'], series: ['Series', 'tv.svg'], recent: ['Recently Watched', 'history.svg']};
const feeds = {
    movie: {trending: 'Trending Movies', now_playing: 'Now Playing', popular: 'Popular Movies',
        top_rated: 'Top Rated Movies', upcoming: 'Upcoming Movies'},
    series: {trending: 'Trending Series', airing_today: 'Airing Today', on_the_air: 'On the Air',
        popular: 'Popular Series', top_rated: 'Top Rated Series'},
};
const neutral = {light: '#00000012', dark: '#FFFFFF16'};
const active = {light: '#00000038', dark: '#FFFFFF45'};
const selected = {light: '#00000024', dark: '#FFFFFF30'};
const posterSelectionInk = {light: '#FF5700', dark: '#FFFFFFCC'};
const posterSelectionFill = lightAppearance ? '#FF57003D' : '#FFFFFF26';
const seasonWidths = [186, 195, 205, 218];

function viewUpdate(ids, variables = {}, relayout = true) {
    return {variables, update: {ids, relayout}};
}
function set(id, text) { return {[id]: {text}}; }
function fileImage(path) { return path ? {type: 'file', src: path} : null; }
function dataList(src, select = '') { return {data: {type: 'basic', src}, select}; }
function jsonAction(src, variables) { return {type: 'json', src, ...variables && {variables}}; }
function runAction(command, args = [], async = false) {
    return {type: 'script', src: 'run', args: ['ui', command, '{var:session}', ...args], async};
}
function request(scope, args) {
    const fields = [scope, ...args];
    return [runAction('begin', fields), runAction('load', fields, true)];
}

function zoomIndex(value) {
    const numeric = Number.parseInt(value, 10);
    return Number.isInteger(numeric) ? Math.min(3, Math.max(0, numeric)) : 1;
}
function zoomStep(value, direction) {
    return direction === 'reset' ? 1 : zoomIndex(zoomIndex(value) + (direction === '-1' ? -1 : 1));
}
function geometry(zoom) {
    const target = [800, 900, 1000, 1120][zoom];
    const point = $.NSEvent.mouseLocation;
    const screens = unwrap($.NSScreen.screens);
    const screen = screens.find(item => {
        const bounds = item.frame;
        return point.x >= bounds.origin.x && point.y >= bounds.origin.y &&
            point.x < bounds.origin.x + bounds.size.width && point.y < bounds.origin.y + bounds.size.height;
    }) || screens[0];
    const visible = screen ? screen.visibleFrame.size : {width: 1400, height: 1000};
    const width = Math.min(target, Math.max(1, Math.floor(visible.width) - 60));
    const portrait = Math.floor((Math.floor((width - 36 - 35) / 6) - 8) / 2);
    const nonPoster = 196;
    const fit = Math.floor((Math.floor((visible.height - 24 - nonPoster) / 2) - 8) / 3);
    const units = Math.max(1, Math.min(portrait, fit));
    const cardHeight = 3 * units + 8;
    const height = nonPoster + 2 * cardHeight;
    return {width, height, cardHeight, posterWidth: 2 * units, posterHeight: 3 * units, gridHeight: 2 * cardHeight + 19,
        title: [11, 12, 14, 16][zoom], meta: [10, 11, 12, 13][zoom]};
}

function measure(text, size, weight = 0) {
    const font = $.NSFont.systemFontOfSizeWeight(size, weight);
    const attrs = $.NSDictionary.dictionaryWithObjectForKey(font, $.NSFontAttributeName);
    return Math.ceil($(text).sizeWithAttributes(attrs).width);
}

function browseHeadingFont(layout) {
    return {size: layout.title + 9, weight: 'semibold'};
}

function fonts(layout) {
    const headingFont = browseHeadingFont(layout);
    const ascent = $.NSFont.systemFontOfSizeWeight(headingFont.size, $.NSFontWeightSemibold).ascender;
    const top = 2 + Math.round(ascent - $.NSFont.systemFontOfSize(13).ascender);
    return {
        search: {font: {size: layout.title + 5}}, categoryText: {font: {size: layout.meta + 2, weight: 'medium'}},
        seasonText: {font: {size: layout.meta + 2, weight: 'medium'}},
        section: {font: headingFont},
        posterCaptionGroup: {constraints: {region: 'centre', insets: {top, left: 14, right: 12}}},
    };
}

function categoryFields(mode) {
    const [name, icon] = categories[mode] || categories.movie;
    return {categoryText: {text: name}, categoryIcon: {image: {...fileImage(icon), size: {width: 18}}},
        standardBrowseFooter: {hidden: mode === 'recent'}, historyBrowseFooter: {hidden: mode !== 'recent'},
        category: {accessibility: {label: 'Browse category, ' + name}}};
}
function keyboard() { return parse(read(assets + '/keyboard.json'), {}); }
function canPickFeed(mode, query) { return !!settings.tmdb && !!feeds[mode] && !query; }
function headingFields(mode, query, feed, layout) {
    const title = query ? 'Search Results' : mode === 'recent' ? 'Recently Watched' :
        feeds[mode][feed] || feeds[mode].trending;
    const picker = canPickFeed(mode, query);
    const font = browseHeadingFont(layout);
    return {section: {text: title, font},
        sectionHeading: {constraints: {region: 'left', insets: {top: 3, left: 7},
            size: {width: measure(title, font.size, $.NSFontWeightSemibold) + (picker ? 34 : 6)}}},
        movieFeedPicker: {hidden: !picker},
        browseKeys: {text: keyboard()[picker ? 'browseKeysWithLists' : 'browseKeys'] || ''}};
}

function caption(card, layout) {
    if (!card) return {title: '', detail: '', width: 1};
    const title = card.media.name;
    const detail = [release(card.media), card.resume && episodeCode(card.resume)].filter(Boolean).join(' · ');
    return {title, detail, width: Math.max(1, Math.min(measure(title, 13) + 5, Math.floor(layout.width / 2) - 70))};
}
function captionFields({title, detail, width}) {
    return {posterCaption: {text: title, constraints: {region: 'left', size: {width}}},
        posterCaptionDetail: {text: detail}};
}
function gridVariables(focused) {
    return {focusPosters: focused, gridBorderWidth: focused ? 3 : 0, gridFocusInset: focused ? posterSelectionFill : '#FFFFFF00'};
}
function borderStyle(focused) {
    return {border: {width: focused ? 3 : 0, colour: posterSelectionInk}, background: focused ? posterSelectionFill : '#FFFFFF00'};
}
function browserFocus(target, index, takeFocus = true) {
    const focused = target === 'posters';
    const fields = {categoryGroup: {background: target === 'category' ? active : neutral},
        categoryOverlay: {hidden: true}, movieFeedOverlay: {hidden: true}};
    if (Number.isInteger(index) && index >= 0) fields['posterTile' + index] = borderStyle(focused);
    if (takeFocus) fields[focused ? 'posterHit' + (index || 0) : target] = {focus: true};
    return viewUpdate(fields, gridVariables(focused), false);
}
function titleAction(card, index) {
    const variables = {titleCard: card, titleIndex: String(index), titlePreviousIndex: '{var:gridIndex}', titleZoom: '{var:zoom}'};
    const args = Object.keys(variables).map(key => '{var:' + key + '}');
    return [jsonAction({}, variables), ...request('title', args), runAction('movie-artwork', args, true)];
}
function removeAction(card, index) {
    return runAction('history', ['remove', card, '{value:search.text}', '{var:page}', '{var:zoom}', String(index), '{var:category}']);
}
function posterViews(cards, selectedIndex, layout, focus = '{var:focusPosters}') {
    const bounds = {position: 'top', stretch: 'horizontal', insets: {top: 5}, size: {height: layout.gridHeight}};
    const captions = cards.map(card => caption(card, layout));
    const payloads = cards.map(card => JSON.stringify(card));
    const tiles = cards.map((card, index) => {
        const name = card.media.name + (release(card.media) ? ' (' + release(card.media) + ')' : '');
        const styles = borderStyle(false);
        if (index === selectedIndex && typeof focus !== 'boolean') {
            styles.border.width = '{var:gridBorderWidth}';
            styles.background = '{var:gridFocusInset}';
        }
        const shortcut = (key, next) => {
            let action = {};
            if (next === null) action = browserFocus('search', index);
            else if (next !== index) {
                action = viewUpdate({...captionFields(captions[next]), ['posterTile' + index]: borderStyle(false),
                    ['posterTile' + next]: borderStyle(true), ['posterHit' + next]: {focus: true}},
                    {gridIndex: String(next), selectedCard: payloads[next], ...gridVariables(true)});
            }
            const update = jsonAction(action);
            return {shortcut: key, action: settings.sound && next !== null && next !== index ?
                [update, runAction('selection-sound', [], true)] : update};
        };
        const shortcuts = [shortcut('↑', index >= 6 ? index - 6 : null),
            shortcut('↓', index - index % 6 + 6 < cards.length ? Math.min(index + 6, cards.length - 1) : index),
            shortcut('←', Math.max(0, index - 1)), shortcut('→', Math.min(cards.length - 1, index + 1))];
        if (card.fromHistory) for (const key of ['⌘⌫', '⌘\u007f']) shortcuts.push({shortcut: key, action: removeAction(payloads[index], index)});
        return {type: 'view', layout: 'stack', constraints: {position: 'top', stretch: 'horizontal', size: {height: layout.cardHeight}},
            shortcuts, components: [
                {type: 'view', layout: 'border', id: 'posterTile' + index, padding: 4, cornerradius: 12, ...styles,
                    constraints: {position: 'centre', stretch: 'vertical', size: {width: layout.posterWidth + 8}},
                    components: [{type: 'imageview', id: 'posterArtwork' + index, resize: 'fit', cornerradius: 8,
                        image: fileImage(card.artwork || 'poster-placeholder.png'), constraints: {region: 'top', size: {height: layout.posterHeight}}}]},
                {type: 'button', id: 'posterHit' + index, text: '', bordered: false, focus: index === selectedIndex ? focus : false,
                    tooltip: name, accessibility: {label: name}, events: [{triggers: 'actioned', action: titleAction(payloads[index], index)}]},
            ]};
    });
    const rows = cards.map((card, index) => ({uid: String(index), entry: payloads[index], index: String(index),
        caption: captions[index].title, detail: captions[index].detail, captionWidth: captions[index].width}));
    const pointer = {type: 'dataview', id: 'posterPointer', hidden: !cards.length, cols: 6, spacing: 7, background: null,
        opacity: 0, autoadjustcontentinsets: false, constraints: bounds,
        cell: {height: layout.cardHeight + 6, root: {type: 'view', layout: 'stack', components: []}},
        data: {type: 'basic', src: rows}, behaviour: {selection: {hover: true, allowempty: true}},
        events: [{triggers: 'changed', action: jsonAction(viewUpdate(captionFields({
            title: '{var:hoverCaption}', detail: '{var:hoverDetail}', width: '{var:hoverWidth}'})),
            {hoverCaption: '{value:self.selected.caption}', hoverDetail: '{value:self.selected.detail}',
                hoverWidth: '{value:self.selected.captionWidth}'})},
        {triggers: ['actioned', 'clicked'], action: titleAction('{value:posterPointer.selected.entry}', '{value:posterPointer.selected.index}')} ]};
    if (cards[0]?.fromHistory) pointer.menu = [{text: 'Remove from Recently Watched',
        action: removeAction('{value:posterPointer.selected.entry}', '{value:posterPointer.selected.index}')}];
    return {posters: {type: 'view', id: 'posters', layout: 'grid', cols: 6, rows: 2, spacing: 7, constraints: bounds,
        components: tiles}, posterPointer: pointer};
}

function sidebarWidth(layout) { return Math.min(344, Math.max(214, Math.floor((layout.width + 36) * .31))); }
function seriesStill(layout) {
    const width = layout.width + 36 - sidebarWidth(layout);
    return {width, height: Math.max(1, Math.min(Math.floor(width * 9 / 16), layout.height - 112))};
}
function textWidth(layout) {
    const width = seriesStill(layout).width;
    return Math.max(1, Math.min(Math.floor(width / 2), width - 310));
}
function railRows(layout, count) {
    const available = layout.height - Math.floor(Math.floor(sidebarWidth(layout) * 1.5) * .51) - 43;
    const capacity = Math.max(1, Math.floor((available + 3) / 56));
    return Math.min(capacity, Math.max(1, count || capacity));
}
function railFrame(layout, count) {
    return {position: 'bottom', stretch: 'horizontal', size: {height: 29 + railRows(layout, count) * 56 - 3},
        insets: {left: 14, bottom: 14, right: 14}};
}
function logoFrame(layout, aspect) {
    const limit = Math.min(311, Math.max(1, Math.floor(layout.height / 3) * 2 - 80));
    const width = aspect > 0 ? Math.round(Math.min(limit, aspect * 106)) : limit;
    return {position: 'bottom', size: {width: Math.max(1, width), height: aspect > 0 ? Math.max(1, Math.round(width / aspect)) : 106}};
}
function seasonSurface(highlighted) { return highlighted ? '#55575242' : '#55575212'; }
function seasonControl(zoom, highlighted = false, series = true) {
    return {hidden: !series, background: seasonSurface(highlighted),
        constraints: {position: 'topright', size: {width: seasonWidths[zoom], height: 42}, insets: {top: 18, right: 18}}};
}
function streamPanelFrame(series) {
    return {insets: series ? {top: 68, left: 20, bottom: 7, right: 18} :
        {top: 14, left: 14, bottom: 14, right: 11}};
}
function detailsGeometry(series, zoom, layout, count, aspect) {
    const left = series ? sidebarWidth(layout) : Math.floor(layout.height / 3) * 2;
    const height = Math.floor(left * 1.5);
    return {
        detailBody: {constraints: {insets: {top: 0, left: 0, right: 0, bottom: 0}}},
        detailSidebar: {constraints: {region: 'left', size: {width: left}, insets: {right: 0}}},
        detailBack: {background: neutral, constraints: {position: 'topleft', size: {width: 42, height: 42}, insets: {top: 12, left: 12}}},
        moviePanel: {hidden: false}, movieLogo: {constraints: logoFrame(layout, aspect)},
        moviePoster: {constraints: {position: 'top', stretch: 'horizontal', size: {height}}},
        detailRight: {constraints: {region: 'centre', insets: series ? {top: 0, left: 0, right: 0, bottom: 0} :
            {top: 18, left: 20, right: 18, bottom: 18}}},
        seriesNavigation: {hidden: !series, constraints: railFrame(layout, count)}, episodePane: {hidden: !series},
        episodeHero: {constraints: {region: 'top', size: {height: seriesStill(layout).height}}},
        episodePreviewCopy: {constraints: {position: 'left', stretch: 'vertical', size: {width: textWidth(layout)}}},
        streamPanel: {constraints: streamPanelFrame(series)},
        seasonControl: seasonControl(zoom, false, series),
    };
}
function detailLayer(showFiles, series = true) {
    const nested = showFiles && series;
    const destination = nested ? 'episode preview' : 'poster grid';
    return {episodePreview: {hidden: showFiles}, streamPanel: {hidden: !showFiles, constraints: streamPanelFrame(series)}, sourceSeasonShortcutHint: {hidden: !nested},
        detailBack: {background: neutral, accessibility: {label: 'Back to ' + destination}, tooltip: 'Return to the ' + destination},
        seasonOverlay: {hidden: true}};
}
