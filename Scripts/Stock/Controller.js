const uuidPattern = /^[a-f0-9-]{36}$/i;
const pageSize = 12;
const downloadLinks = ['play', 'alternate', 'copy', 'download-start', 'download-toggle', 'download', 'download-progress'];
function zoomFor(session) { return zoomIndex(state(session, 'zoom', parse(read(cacheRoot + '/ui-browser-zoom'), 1))); }
function changeZoom(session, zoom) {
    setState(session, 'zoom', zoom);
    write(cacheRoot + '/ui-browser-zoom', String(zoom));
}
function responseWindow(layout) { return {resize: {width: layout.width + 36, height: layout.height}}; }

function browseSearchIcon() {
    const artwork = settings.kernelIcon ? 'search-kernel.png' : 'search.png';
    return {...fileImage(artwork), size: {width: settings.kernelIcon ? 51 : 21}};
}

function init(query) {
    const session = unique();
    let mode = settings.start;
    query = (query || '').trim();
    const prefix = /^(movie|series):\s*/i.exec(query);
    if (prefix) { mode = prefix[1].toLowerCase(); query = query.slice(prefix[0].length); }
    const zoom = zoomFor(session);
    const layout = geometry(zoom);
    setState(session, 'zoom', zoom);
    const kernel = settings.kernelIcon;
    const response = viewUpdate({...fonts(layout), ...categoryFields(mode), ...headingFields(mode, query, 'trending', layout),
        search: {...fonts(layout).search, text: query}, posterStatus: {hidden: true}, posterSpinner: {hidden: false},
        searchIcon: {image: browseSearchIcon(),
            constraints: {region: 'left', size: {width: kernel ? 47 : 27}}},
        searchContents: {constraints: {insets: {left: kernel ? 0 : 7, right: 7}}},
        rightBoundary: {shortcuts: searchBoundary(query)}},
        {session, page: '0', category: mode, zoom: String(zoom), gridCount: '0', gridIndex: '0',
            cards: '[]', selectedCard: '', ...browseMenuVariables(), ...gridVariables(false)});
    response.window = responseWindow(layout);
    const warm = !query ? parse(fromCache(cacheRoot + '/stock-warm-grid-' + mode + '.json', 86400)) : null;
    if (warm?.cards?.length) {
        response.replace = {ids: posterViews(warm.cards, 0, layout)};
        Object.assign(response.variables, {cards: JSON.stringify(warm.cards), selectedCard: JSON.stringify(warm.cards[0]),
            gridCount: String(warm.cards.length)});
        Object.assign(response.update.ids, captionFields(caption(warm.cards[0], layout)), {
            range: {text: '1–' + warm.cards.length + ' of ' + warm.total}, next: {enabled: warm.cards.length < warm.total},
            previous: {enabled: false}, posterSpinner: {hidden: true},
        });
        setState(session, 'grid', warm.cards);
    }
    return response;
}

function cycle(values, current, direction) {
    const index = values.indexOf(current);
    return index < 0 ? values[0] : values[(index + (direction === '-1' ? -1 : 1) + values.length) % values.length];
}
function decodeCard(argument) {
    const card = parse(argument);
    return card && mediaID(card.media?.id) && (card.media.type === 'movie' || card.media.type === 'series') ? card : null;
}
function resetRequest(session, scope, args) {
    let feed;
    if (scope === 'movie-feed') {
        const [choice, zoom, mode, query] = args;
        if (!canPickFeed(mode, query) || !feeds[mode][choice]) return null;
        feed = choice;
        scope = 'catalog';
        args = ['', mode, '0', 'feed', zoom];
    } else if (scope === 'cycle-category') {
        const [query, mode, direction, zoom] = args;
        const target = cycle(Object.keys(categories), mode, direction);
        scope = 'catalog';
        args = [query, target, '0', 'category', zoom];
    } else if (scope === 'cycle-season') {
        const [card, encodedSeasons, current, direction] = args;
        const options = parse(encodedSeasons, []).filter(number => Number.isInteger(number) && number > 0);
        if (!options.length) return null;
        scope = 'season';
        args = [card, String(cycle(options, Number(current), direction)), current];
    }
    if (scope === 'catalog' || scope === 'zoom-catalog') {
        if (!categories[args[1]]) return null;
        feed ||= state(session, 'feed-' + args[1], 'trending');
    }
    return {scope, args, feed};
}
function requestSlot(scope) {
    if (scope === 'open-streams' || scope === 'streams') return 'sources';
    if (scope === 'episode') return 'episode';
    return 'base';
}
function routeToken(request) {
    const args = request.scope === 'episode' ? request.args.slice(0, 2) : request.args;
    return keyFor(JSON.stringify([request.scope, args, request.feed]));
}
function seriesFocus(target, session) {
    const focus = target === 'episodes' && state(session, 'rail') ? 'liveEpisodeRail' : target;
    return viewUpdate({seasonOverlay: {hidden: true}, seasonControl: {background: seasonSurface(target === 'season')},
        [focus]: {focus: true}}, {seasonOpen: 'false'}, false);
}

function browseBegin(session, req) {
    const [query, mode, , action, initialZoom] = req.args;
    const zoom = req.scope === 'zoom-catalog' ? zoomStep(initialZoom, action) : zoomIndex(initialZoom);
    const layout = geometry(zoom);
    const warm = action === 'launch' && state(session, 'grid', []).length;
    const fields = {...categoryFields(mode), ...headingFields(mode, query, req.feed, layout), searchIcon: {image: browseSearchIcon()},
        categoryOverlay: {hidden: true}, movieFeedOverlay: {hidden: true}, posterStatus: {hidden: true}};
    if (!warm) {
        Object.assign(fields, {range: {text: ''}, posterSpinner: {hidden: false},
            next: {enabled: false}, previous: {enabled: false}});
    }
    fields.rightBoundary = {shortcuts: searchBoundary(query.trim())};
    return viewUpdate(fields, {category: mode});
}

function getBrowse(session, req) {
    const [raw, mode, rawPage, action, rawZoom, rawIndex] = req.args;
    const query = (raw || '').trim();
    const zooming = req.scope === 'zoom-catalog';
    const zoom = zooming ? zoomStep(rawZoom, action) : zoomIndex(rawZoom);
    const layout = geometry(zoom);
    const desired = Math.max(0, (Number(rawPage) || 0) + (!zooming && action === 'next' ? 1 : !zooming && action === 'previous' ? -1 : 0));
    const feed = query || mode === 'recent' ? 'trending' : req.feed || 'trending';
    let cards, total, page, end;
    if (feed !== 'trending' && settings.tmdb) {
        const alternate = alternateFeed(mode, feed, desired, pageSize);
        cards = alternate.titles.map(media => ({media}));
        ({total, page, end} = alternate);
    } else {
        const all = mode === 'recent' ? history().recent
            .filter(item => !query || item.media.name.toLowerCase().includes(query.toLowerCase()) ||
                item.episode?.name?.toLowerCase().includes(query.toLowerCase()))
            .map(item => ({media: item.media, resume: item.episode, fromHistory: true})) :
            catalogPage(mode, query).map(media => ({media}));
        const unique = Array.from(new Map(all.map(card => [card.media.id, card])).values());
        total = unique.length;
        page = Math.max(0, Math.min(desired, Math.floor(Math.max(0,total - 1) / pageSize)));
        end = Math.min(total, page * pageSize + pageSize);
        cards = unique.slice(page * pageSize, end);
    }
    const urls = cards.map(card => posterURL(card.media));
    const launch = !zooming && action === 'launch';
    const pictures = launch ? Object.fromEntries(urls.filter(Boolean).map(url => [url, cachedImagePath(url)])) : cachedImages(urls);
    cards = cards.map((card, index) => ({...card, artwork: pictures[urls[index]] || undefined}));
    const focus = zooming || ['feed', 'next', 'previous', 'history'].includes(action);
    const index = Math.max(0, Math.min(cards.length - 1, zooming || action === 'history' ? (Number(rawIndex) || 0) : 0));
    const selection = cards[index];
    if (state(session, 'pending-base') !== routeToken(req) && action !== 'history') return {};
    changeZoom(session, zoom);
    setState(session, 'grid', cards);
    if (!query && mode !== 'recent') {
        setState(session, 'feed-' + mode, feed);
        if (feed === 'trending' && page === 0)
            write(cacheRoot + '/stock-warm-grid-' + mode + '.json', JSON.stringify({cards, total}));
    }
    const output = viewUpdate({...fonts(layout), ...categoryFields(mode), ...headingFields(mode, query, feed, layout),
        ...captionFields(caption(selection, layout)), posterSpinner: {hidden: true},
        posterStatus: {hidden: cards.length > 0, text: mode === 'recent' ? 'Nothing recently watched' : 'No matching titles'},
        range: {text: total ? (page * pageSize + 1) + '–' + end + ' of ' + total : ''},
        previous: {enabled: page > 0}, next: {enabled: end < total}},
        {page: String(page), zoom: String(zoom), gridIndex: String(index), gridCount: String(cards.length),
            cards: JSON.stringify(cards), selectedCard: selection ? JSON.stringify(selection) : '', ...(focus ? gridVariables(cards.length > 0) : {})});
    output.replace = {ids: posterViews(cards, index, layout)};
    if (launch) {
        const pending = urls.some((url, index) => url && !cards[index].artwork);
        setState(session, 'launch', {token: routeToken(req), cards, urls, revision: 0, finished: !pending,
            warm: !query && feed === 'trending' && mode !== 'recent' ? {mode, total} : null});
        if (pending) output.pulse = {src: 'run', args: ['ui', 'launch-poster-progress', '{var:session}', '{var:launchPosterRevision}'], interval: .2};
    } else {
        const launchState = state(session, 'launch');
        if (launchState && !launchState.finished) output.pulse = {interval: 0};
    }
    if (zooming) output.window = responseWindow(layout);
    return output;
}

function refreshLaunchPosters(session) {
    const deadline = Date.now() + 8000;
    let launch = state(session, 'launch');
    while (!launch && Date.now() < deadline) {
        $.NSThread.sleepForTimeInterval(.065);
        launch = state(session, 'launch');
    }
    if (!launch || launch.finished) return {};
    const pending = launch.urls.map((url, index) => ({url, index}))
        .filter(({url, index}) => url && !launch.cards[index].artwork);
    for (let offset = 0; offset < pending.length; offset += 4) {
        if (state(session, 'pending-base') !== launch.token) return {};
        const batch = pending.slice(offset, offset + 4);
        const paths = cachedImages(batch.map(item => item.url));
        for (const {url, index} of batch) launch.cards[index].artwork = paths[url] || undefined;
        if (state(session, 'pending-base') !== launch.token) return {};
        launch.revision++;
        launch.finished = offset + 4 >= pending.length;
        setState(session, 'launch', launch);
    }
    if (launch.warm) write(cacheRoot + '/stock-warm-grid-' + launch.warm.mode + '.json',
        JSON.stringify({cards: launch.cards, total: launch.warm.total}));
    return {};
}

function launchProgress(session, revision) {
    const launch = state(session, 'launch');
    if (!launch || state(session, 'pending-base') !== launch.token) return {pulse: {interval: 0}};
    const changes = {};
    if (String(launch.revision) !== revision) {
        launch.cards.forEach((card, index) => {
            if (card.artwork) changes['posterArtwork' + index] = {image: fileImage(card.artwork)};
        });
        setState(session, 'grid', launch.cards);
    }
    return {...viewUpdate(changes, {launchPosterRevision: String(launch.revision), cards: JSON.stringify(launch.cards)}, false),
        ...(launch.finished ? {pulse: {interval: 0}} : {})};
}

function titleBegin(session, req, card) {
    const series = card.media.type === 'series';
    const zoom = zoomIndex(req.args[3]);
    const layout = geometry(zoom);
    const title = card.media;
    const loading = {data: {type: 'basic', src: []}, placeholder: 'Loading streams…', focus: !series};
    const detailSize = detailsGeometry(series, zoom, layout);
    const fields = {...captionFields(caption(card, layout)), ...detailSize,
        ...detailLayer(!series, series), ...movieArtFields(title, null, series, layout, true), ...episodeFields(null, layout),
        browser: {hidden: !series}, detail: {hidden: false, opacity: series ? 0 : 1, appearance: 'dark'},
        movieSummary: {text: title.description || '', tooltip: title.description || ''},
        movieFacts: {text: [release(title), title.runtime, ...(title.genres || []).slice(0, 2)].filter(Boolean).join(' · ')},
        seasonText: {text: 'Season'}, season: {enabled: false}, seasonSummary: {text: ''},
        episodes: {...dataList([]), placeholder: ''}, liveEpisodeRail: {hidden: true}, streams: loading, status: status()};
    if (series) fields.movieIdentity = {...ratings(null, null, true).movieIdentity};
    fields.moviePoster = {...detailSize.moviePoster, ...fields.moviePoster};
    fields.detailBack = {...detailSize.detailBack, ...fields.detailBack};
    fields.seasonControl = {...detailSize.seasonControl, ...fields.seasonControl};
    const [cardArgument, index = '0', previous = index] = req.args;
    if (index !== previous) {
        fields['posterTile' + previous] = borderStyle(false);
        fields['posterTile' + index] = borderStyle(true);
    }
    setState(session, 'rail', null);
    setState(session, 'switching-season', null);
    setState(session, 'prepared-season-rail', null);
    setState(session, 'art', null);
    setState(session, 'episodes', []);
    setState(session, 'sources', []);
    setState(session, 'source-accent', selected);
    setState(session, 'selection', '');
    setState(session, 'pending-episode', null);
    setState(session, 'pending-sources', null);
    setState(session, 'pending-art', routeToken(req));
    return viewUpdate(fields, {card: cardArgument, requestedEpisode: '', seasonNumber: '', detailMode: title.type,
        seasons: '[]', detailLayer: series ? 'preview' : 'streams', seasonOpen: 'false', gridIndex: index,
        selectedCard: cardArgument, sourceAccent: selected, movieLogoAspect: '', activeSourceUID: '',
        episodeStillPath: '', activeEpisodeUID: '', episodeCount: '', seasonCycleNumber: '', seriesOpening: series ? 'true' : 'false'});
}

function readSeason(session, req, card) {
    const prior = state(session, 'art') || cachedTitleArt(card.media);
    const matching = !prior && settings.tmdb ? beginTMDBRequest('find/' + card.media.id, {external_source: 'imdb_id'}) : null;
    const all = episodeList(card.media);
    const seasons = Array.from(new Set(all.map(episode => episode.season)));
    const current = req.scope === 'season' ? Number(req.args[1]) :
        (seasons.includes(card.resume?.season) ? card.resume.season : seasons[0]);
    const batch = all.filter(episode => episode.season === current);
    const watched = history().watched;
    const picked = batch.find(episode => episode.id === card.resume?.id) ||
        batch.find(episode => watched[episode.id] == null) || batch[0];
    const artwork = prior || titleArt(card.media, matching);
    const opening = req.scope === 'title';
    const zoom = zoomFor(session);
    const layout = geometry(zoom);
    const runtimeRequest = !opening ? beginEpisodeRuntime(card.media, picked) : null;
    const still = !opening && picked ? stillPath(picked) : null;
    const runtime = finishEpisodeRuntime(runtimeRequest, picked);
    const preview = episodeFields(picked, layout, still, runtime, zoom);
    if (state(session, 'pending-base') !== routeToken(req)) return {};
    setState(session, 'art', artwork);
    setState(session, 'episodes', batch);
    setState(session, 'selection', picked?.id || '');
    const rail = episodeRail(session, batch, picked?.id, layout, artwork, opening);
    const fields = {...detailLayer(false), ...preview, seasonText: {text: current ? 'Season ' + current : 'Season'},
        season: {enabled: seasons.length > 0}, seasonSummary: {text: batch.length + (batch.length === 1 ? ' episode' : ' episodes')},
        seriesNavigation: {hidden: !!rail, constraints: railFrame(layout, batch.length)},
        episodes: {...episodeRows(batch, picked?.id), placeholder: batch.length ? '' : 'No episodes available', focus: !rail},
        liveEpisodeRail: rail ? {...rail, opacity: opening ? 0 : 1, focus: !opening} : {hidden: true}};
    if (opening || !prior) Object.assign(fields, movieArtFields(card.media, artwork, true, layout));
    // AppKit starts animated images even while the Details view is hidden.
    if (opening && rail) fields.seriesPreviewLogo.image = null;
    setState(session, 'prepared-season-rail', !opening && rail ? state(session, 'rail') : null);
    setState(session, 'switching-season', null);
    if (!rail) Object.assign(fields, {browser: {hidden: true}, detail: {opacity: 1}});
    return viewUpdate(fields, {requestedEpisode: picked ? JSON.stringify(picked) : '', activeEpisodeUID: picked?.id || '',
        seasonNumber: current ? String(current) : '', seasons: JSON.stringify(seasons), episodeStillPath: still || '',
        detailLayer: 'preview', seasonOpen: 'false',
        episodeCount: String(batch.length), seasonCycleNumber: current ? String(current) : '',
        seriesOpening: opening && rail ? 'true' : 'false'});
}

function sourcesOutput(media, episode, session, focus) {
    let rows = [];
    let message = '';
    try {
        rows = streamRows(media, episode, session);
        if (!rows.length) message = 'No direct streams available.';
    } catch (error) {
        setState(session, 'sources', []);
        message = error.message || 'Could not load sources.';
    }
    const transfers = currentTransfers();
    const accent = state(session, 'source-accent', selected);
    const output = viewUpdate({streams: {...dataList(rows.map(row => nativeRow(row, transfers[row.sourceKey], accent)), rows[0]?.uid || ''),
        placeholder: rows.length ? '' : 'Streams unavailable', focus}, status: status(message)},
        {activeSourceUID: rows[0]?.uid || '', downloadRevision: ''});
    if (rows.some(row => transfers[row.sourceKey])) output.pulse = downloadPulse();
    return output;
}

function begin(session, req) {
    if (req.scope === 'catalog' || req.scope === 'zoom-catalog') return browseBegin(session, req);
    const card = decodeCard(req.args[0]);
    if (!card) return {};
    if (req.scope === 'title') return titleBegin(session, req, card);
    const episode = parse(req.args[1]);
    if (req.scope === 'episode') {
        if (req.args[1] === req.args[2] || !episode?.id) return {};
        if (state(session, 'selection') !== episode.id) playTick(true);
        setState(session, 'selection', episode.id);
        const fields = episodeFields(episode, geometry(zoomFor(session)));
        delete fields.episodeThumb;
        return viewUpdate({...detailLayer(false), ...fields},
            {requestedEpisode: req.args[1], activeEpisodeUID: episode.id, detailLayer: 'preview'});
    }
    if (req.scope === 'season') {
        if (req.args[1] === req.args[2]) return {};
        setState(session, 'switching-season', routeToken(req));
        setState(session, 'pending-episode', null);
        setState(session, 'pending-sources', null);
        return viewUpdate({seasonOverlay: {hidden: true}},
            {seasonOpen: 'false', seasonCycleNumber: req.args[1]}, false);
    }
    if (req.scope === 'open-streams') {
        setState(session, 'pending-episode', null);
        if (episode?.id) setState(session, 'selection', episode.id);
        const still = cachedImagePath(catalogImage(episode?.thumbnail, 'episode'));
        const zoom = zoomFor(session);
        const preview = episodeFields(episode, geometry(zoom), still, null, zoom);
        return viewUpdate({...detailLayer(true), ...preview, streams: {...dataList([]), placeholder: 'Loading files…', focus: true}},
            {detailLayer: 'streams', requestedEpisode: req.args[1], activeEpisodeUID: episode?.id || ''});
    }
    if (req.scope === 'streams') return viewUpdate({streams: {...dataList([]), placeholder: 'Loading files…'}});
    return {};
}

function load(session, req) {
    if (req.scope === 'catalog' || req.scope === 'zoom-catalog') return getBrowse(session, req);
    const card = decodeCard(req.args[0]);
    if (!card) return {};
    const episode = parse(req.args[1]);
    if (req.scope === 'title' || req.scope === 'season') {
        return card.media.type === 'movie' ? sourcesOutput(card.media, null, session, true) : readSeason(session, req, card);
    }
    if (req.scope === 'open-streams' || req.scope === 'streams') return sourcesOutput(card.media, episode, session, true);
    if (req.scope === 'episode' && episode?.id) {
        const runtimeRequest = beginEpisodeRuntime(card.media, episode);
        const still = stillPath(episode);
        const runtime = finishEpisodeRuntime(runtimeRequest, episode);
        const zoom = zoomFor(session);
        return viewUpdate(episodeFields(episode, geometry(zoom), still, runtime, zoom),
            {episodeStillPath: still || ''});
    }
    return {};
}

function browseMenuVariables() {
    return {browseMenuText: lightAppearance ? '#24262B' : '#F4F4F4',
        categoryMenuIconSuffix: lightAppearance ? '-selected' : ''};
}

function browseMenuStyle() {
    return lightAppearance
        ? {background: '#F1ECE7', border: {colour: '#24262B24', width: 1}}
        : {background: '#35353BF2', border: {colour: '#FFFFFF26', width: 1}};
}

function browsePicker(command, session, fields) {
    const [mode, query, zoom, selection, payload] = fields;
    const map = keyboard();
    const palette = browseMenuVariables();
    if (command === 'category-open' && map.categorySelections?.[mode]) {
        const output = browserFocus('category', Number(selection), false);
        const category = map.categorySelections[mode];
        for (const patch of Object.values(category)) {
            if (patch.colour === '{var:browseMenuText}') patch.colour = palette.browseMenuText;
            if (patch.image?.src) {
                patch.image.src = patch.image.src.replace('{var:categoryMenuIconSuffix}', palette.categoryMenuIconSuffix);
            }
        }
        Object.assign(output.update.ids, category, {categoryOverlay: {hidden: false}, categoryMenu: browseMenuStyle(),
            searchIcon: {image: browseSearchIcon()}});
        output.update.ids.categoryMenuFrost = {image: fileImage(menuFrost(parse(payload, []), geometry(zoomIndex(zoom)), true))};
        Object.assign(output.variables, palette, {activeCategoryChoice: mode});
        return output;
    }
    if (!canPickFeed(mode, query) || !map.feedChoices?.[mode]) return {};
    const choice = state(session, 'feed-' + mode, 'trending');
    const choices = map.feedChoices[mode].map(row => {
        const icon = row['movieFeedIcon.image'];
        return {...row, 'movieFeedLabel.colour': palette.browseMenuText,
            'movieFeedIcon.image': lightAppearance ? {...icon, src: contrastIcon(icon.src.replace(/\.svg$/, ''))} : icon};
    });
    const output = browserFocus('movieFeedChoices', Number(selection), false);
    Object.assign(output.update.ids, {movieFeedOverlay: {hidden: false},
        movieFeedMenu: browseMenuStyle(), searchIcon: {image: browseSearchIcon()},
        movieFeedMenuFrost: {image: fileImage(menuFrost(parse(payload, []), geometry(zoomIndex(zoom)), false))},
        movieFeedChoices: {...dataList(choices, choice), focus: true}});
    output.variables.activeFeedChoice = choice;
    return output;
}

function back(session, fields, command) {
    const [count, index, mode, layer, overlay] = fields;
    if (overlay === 'true') return seriesFocus('season', session);
    if (mode === 'series' && layer === 'streams' && command === 'back') {
        setState(session, 'pending-sources', null);
        const output = seriesFocus('episodes', session);
        Object.assign(output.update.ids, detailLayer(false));
        output.variables.detailLayer = 'preview';
        return output;
    }
    for (const key of ['base', 'art', 'episode', 'sources']) setState(session, 'pending-' + key, null);
    setState(session, 'rail', null);
    setState(session, 'switching-season', null);
    const output = browserFocus(count > 0 && command === 'back' ? 'posters' : 'search', Number(index));
    Object.assign(output.update.ids, {browser: {hidden: false}, detail: {hidden: true}});
    return output;
}

function artOutput(session, fields) {
    const card = decodeCard(fields[0]);
    if (!card || card.media.type === 'series') return {};
    const req = {scope: 'title', args: fields, feed: undefined};
    const token = routeToken(req);
    if (state(session, 'pending-art') !== token) return {};
    let art;
    try { art = titleArt(card.media); }
    catch (_) { art = {}; }
    if (state(session, 'pending-art') !== token) return {};
    setState(session, 'art', art);
    const layout = geometry(zoomFor(session));
    const changes = movieArtFields(card.media, art, false, layout);
    const accent = sourceAccent(art);
    setState(session, 'source-accent', accent);
    const rows = state(session,'sources',[]);
    if (rows.length) {
        const transfers = currentTransfers();
        const srcmap = Object.fromEntries(rows.map(row => [row.sourceUID,
            nativeRow(row, transfers[row.sourceKey], accent)]));
        changes.streams = {select: '{var:activeSourceUID}', data: {type: 'basic', modify: {replace: {autoselect: false, srcmap}}}};
    }
    return viewUpdate(changes, {sourceAccent: accent, movieLogoAspect: art.logoAspect ? String(art.logoAspect) : ''});
}

function sourceAccent(artwork) {
    if (!artwork?.poster || !/^#[a-f0-9]{6}$/i.test(artwork.color)) return selected;
    const channels = artwork.color.slice(1).match(/../g).map(pair => parseInt(pair, 16));
    const mean = channels.reduce((sum, value) => sum + value, 0) / 3;
    return '#' + channels.map(value => Math.round(Math.max(22, Math.min(120, 83 + (value - mean) * 1.12)))
        .toString(16).padStart(2, '0')).join('').toUpperCase();
}

function mark(session, fields, wholeSeason) {
    const episode = parse(fields[0]);
    const card = decodeCard(fields[1]);
    if (!episode?.id || !card) return {};
    const batch = state(session, 'episodes', []);
    if (!batch.some(row => row.id === episode.id)) return {};
    const now = cocoaDate();
    updateHistory(record => {
        if (wholeSeason) for (const row of batch) record.watched[row.id] ??= now;
        else if (record.watched[episode.id] == null) record.watched[episode.id] = now;
        else delete record.watched[episode.id];
    });
    const rail = episodeRail(session, batch, episode.id, geometry(zoomFor(session)), state(session, 'art'));
    return viewUpdate({episodes: episodeRows(batch, episode.id), ...(rail ? {liveEpisodeRail: {...rail, opacity: 1}} : {})});
}

function acceptRailRevision(session, page, revision) {
    return withFileLock(cacheRoot + '/stock-rail-' + session + '.lock', () => {
        const previous = state(session, 'rail-revision');
        if (state(session, 'rail') !== page || previous?.page === page && previous.revision >= revision) return false;
        setState(session, 'rail-revision', {page, revision});
        return true;
    });
}

function loadRailSources(session, page, revision, args) {
    // The asynchronous callback can start before the reveal callback has registered the request.
    const deadline = Date.now() + 400;
    while (state(session, 'rail') === page) {
        const current = state(session, 'rail-revision');
        if (current?.revision > revision) return {};
        const marker = state(session, 'pending-sources');
        if (current?.revision === revision && marker === routeToken({scope: 'open-streams', args})) {
            const response = dispatchRequest(session, 'load', 'open-streams', args);
            return state(session, 'rail') === page && state(session, 'rail-revision')?.revision === revision ? response : {};
        }
        if (Date.now() >= deadline) return {};
        $.NSThread.sleepForTimeInterval(.02);
    }
    return {};
}

function railEvent(command, session, fields) {
    const [url, cardText, previous, season, count, gridIndex, layer, opening] = fields;
    const page = state(session, 'rail');
    const match = /#(select|open-sources|mark|mark-season|focus-season|ready|go-back)\/(\d+)\/(\d+)$/.exec(url || '');
    const location = $.NSURL.URLWithString(url || '');
    if (!page || !match || nil(location) || !location.isFileURL ||
        unwrap(location.URLByResolvingSymlinksInPath.path) !==
            unwrap($(cacheRoot + '/' + page).stringByResolvingSymlinksInPath)) return {};
    const card = decodeCard(cardText);
    if (!card || card.media.type !== 'series') return {};
    const episode = state(session, 'episodes', [])[Number(match[2])];
    if (!episode || episode.season !== Number(season)) return {};
    if (state(session, 'switching-season') && match[1] !== 'go-back') return {};
    const isBegin = command === 'episode-rail-begin';
    const entry = JSON.stringify(episode);
    const args = [cardText, entry];
    const revision = Number(match[3]);
    if (match[1] === 'select') {
        if (isBegin || !acceptRailRevision(session, page, revision)) return {};
        setState(session, 'selection', episode.id);
        const response = load(session, {scope: 'episode', args});
        const current = state(session, 'rail-revision');
        if (state(session, 'rail') !== page || current?.page !== page || current.revision !== revision) return {};
        Object.assign(response.variables, {requestedEpisode: entry, activeEpisodeUID: episode.id});
        return response;
    }
    if (isBegin && !acceptRailRevision(session, page, revision)) return {};
    if (match[1] === 'open-sources') return isBegin ? dispatchRequest(session, 'begin', 'open-streams', args) :
        loadRailSources(session, page, revision, args);
    if (match[1] === 'go-back') return isBegin ? back(session, [count, gridIndex, 'series', layer, 'false'], 'back') : {};
    if (match[1] === 'focus-season') {
        if (!isBegin) return {};
        setState(session, 'selection', episode.id);
        const output = seriesFocus('season', session);
        const preview = episodeFields(episode, geometry(zoomFor(session)));
        delete preview.episodeThumb;
        Object.assign(output.update.ids, preview);
        Object.assign(output.variables, {requestedEpisode: entry, activeEpisodeUID: episode.id});
        return output;
    }
    if (match[1] === 'mark' || match[1] === 'mark-season')
        return isBegin ? mark(session, [entry, cardText, season], match[1] === 'mark-season') : {};
    if (state(session, 'prepared-season-rail') === page) return {};
    if (isBegin) {
        const fields = {liveEpisodeRail: {opacity: 1, focus: true}, seriesNavigation: {hidden: true}};
        if (opening === 'true') {
            Object.assign(fields, {browser: {hidden: true}, detail: {opacity: 1},
                seriesPreviewLogo: {image: fileImage(fadedArtwork(state(session, 'art')?.logo, 120))}});
        }
        return viewUpdate(fields, {seriesOpening: 'false'}, false);
    }
    const req = resetRequest(session,'episode',args);
    const token = routeToken(req);
    const prior = state(session, 'pending-episode');
    if (prior && prior !== token) return {};
    setState(session, 'pending-episode', token);
    const response = dispatchRequest(session, 'load', 'episode', args);
    const current = state(session, 'rail-revision');
    return state(session, 'rail') === page && (!current || current.revision === revision) ? response : {};
}

function zoomDetails(session, args) {
    const [current, direction, payload, index, mode, seasons, aspect, still, menu, count, episode, ,
        layer, choice, browseMode, query] = args;
    const target = zoomStep(current, direction);
    const layout = geometry(target);
    changeZoom(session, target);
    const series = mode === 'series';
    const fields = {...fonts(layout), ...detailsGeometry(series, target, layout, Number(count), Number(aspect)),
        detailBackFrost: {image: fileImage(backButtonFrost(state(session, 'art')?.poster, layout, series))}};
    const cards = parse(payload, []);
    if (categories[browseMode]) {
        const feed = state(session, 'feed-' + browseMode, 'trending');
        Object.assign(fields, headingFields(browseMode, (query || '').trim(), feed, layout),
            captionFields(caption(cards[Number(index)], layout)));
    }
    if (series) {
        const card = parse(episode);
        Object.assign(fields, synopsis(card, layout));
        if (still) fields.episodeThumb = episodeThumbnail(still, layout, target);
        const rail = episodeRail(session, state(session, 'episodes', []), state(session, 'selection'), layout, state(session, 'art'));
        if (rail) {
            fields.seriesNavigation.hidden = true;
            fields.liveEpisodeRail = {...rail, opacity: 1};
        }
        if (menu === 'true') {
            const options = parse(seasons, []);
            if (options.length) Object.assign(fields, seasonPicker([seasons, choice || String(options[0]), String(target), still, layer], target).update.ids);
        }
    }
    return {...viewUpdate(fields, {zoom: String(target)}), window: responseWindow(layout),
        replace: {ids: posterViews(cards, Number(index), layout, false)}};
}

function changeHistory(session, fields) {
    const [op, cardText, query, page, zoom, index] = fields;
    const card = decodeCard(cardText);
    if (!['remove', 'clear-recent', 'clear-marks'].includes(op) || (op === 'remove' && !card?.fromHistory)) return {};
    updateHistory(record => {
        if (op === 'clear-marks') record.watched = {};
        else if (op === 'clear-recent') record.recent = [];
        else record.recent = record.recent.filter(item => item.media.id !== card.media.id);
    });
    return getBrowse(session, {scope: 'catalog', args: [query,'recent',page,'history',zoom,index], feed: 'trending'});
}

function dispatchRequest(session, phase, scope, args) {
    const req = resetRequest(session, scope, args);
    if (!req) return {};
    const token = routeToken(req);
    const marker = 'pending-' + requestSlot(req.scope);
    if (phase === 'begin') {
        if (req.scope === 'episode' && req.args[1] === req.args[2] ||
            req.scope === 'season' && req.args[1] === req.args[2]) return {};
        setState(session, marker, token);
        return begin(session, req);
    }
    if (state(session, marker) !== token) return {};
    const response = load(session, req);
    return state(session, marker) === token ? response : {};
}

function maintenance() {
    const names = exists(cacheRoot) ? ObjC.deepUnwrap(files.contentsOfDirectoryAtPathError(cacheRoot, null)) || [] : [];
    const now = Date.now() / 1000;
    for (const name of names) {
        if (!name.startsWith('stock-')) continue;
        const path = cacheRoot + '/' + name;
        const limit = name.startsWith('stock-ticket-') ? 600 : 86400;
        const info = stat(path);
        if (info && now - info.time > limit) erase(path);
    }
    return {};
}

function ui(command, session, args) {
    if (command === 'init') return init(session);
    if (!uuidPattern.test(session || '')) return {};
    switch (command) {
    case 'begin': case 'load': return dispatchRequest(session, command, args[0], args.slice(1));
    case 'launch-maintenance': return maintenance();
    case 'launch-poster-fetch': return refreshLaunchPosters(session);
    case 'launch-poster-progress': return launchProgress(session, args[0]);
    case 'selection-sound': playTick(false); return {};
    case 'list-selection-sound': if (args[0] && args[0] !== args[1]) playTick(true); return {};
    case 'movie-artwork': return artOutput(session, args);
    case 'category-open': case 'movie-feed-open': return browsePicker(command, session, args);
    case 'browser-focus': return browserFocus(args[0], Number(args[1]), args.at(-1) !== 'editing');
    case 'grid-focus': {
        const count = Number(args[0]);
        return browserFocus(count > 0 ? 'posters' : 'search', Math.min(count - 1, Math.max(0, Number(args[1]) || 0)));
    }
    case 'search-right': return caretAtEnd(args[0] || '') ? browserFocus('category', Number(args[1])) : {};
    case 'back': case 'back-to-search': return back(session, args, command);
    case 'series-focus': return args[1] === 'series' ? seriesFocus(args[0], session) : {};
    case 'season-menu': return seasonPicker(args, zoomIndex(args[2]));
    case 'episode-up': return args[0] === 'false' ? {functions: {ids: {episodes: 'selectup'}}} : {};
    case 'episode-rail-begin': case 'episode-rail-load': return railEvent(command, session, args);
    case 'zoom-detail': return zoomDetails(session, args);
    case 'movie-trailer': {
        const card = decodeCard(args[0]);
        if (card?.media.type === 'movie') localAction(trailerURL(card.media));
        return {};
    }
    case 'mark': case 'mark-season': return mark(session, args, command === 'mark-season');
    case 'history': return changeHistory(session, args);
    case 'play': case 'alternate': case 'copy': return openStream(command, args[0]);
    case 'download-start': case 'download-toggle': return prepareDownload(args, session, command === 'download-toggle');
    case 'download': return downloadFile(args, session);
    case 'download-progress': return transferRows(session, args[0]);
    default: return {};
    }
}

function run(arguments_) {
    const [root, mode, command, session, ...args] = arguments_;
    assets = root;
    if (mode !== 'ui') return '{}';
    try {
        return JSON.stringify(ui(command, session, args));
    } catch (error) {
        const message = error.message || 'Popped couldn’t complete the request.';
        try {
            if (command === 'init' || command === 'load' && ['catalog','zoom-catalog','cycle-category','movie-feed'].includes(args[0])) {
                return JSON.stringify(viewUpdate({posterSpinner: {hidden: true}, posterStatus: {hidden: false, text: message}}));
            }
            if (command === 'load' && ['season','cycle-season'].includes(args[0])) {
                const request = resetRequest(session, args[0], args.slice(1));
                if (!request || state(session, 'switching-season') !== routeToken(request)) return '{}';
                setState(session, 'switching-season', null);
                return JSON.stringify(viewUpdate({status: status(message)}, {seasonCycleNumber: request.args[2]}));
            }
            if (command === 'load' && args[0] === 'title' &&
                decodeCard(args[1])?.media.type === 'series')
                return JSON.stringify(viewUpdate({browser: {hidden: true}, detail: {opacity: 1},
                    episodes: {placeholder: 'Episodes unavailable'}, status: status(message)}, {seriesOpening: 'false'}));
        } catch (_) {}
        if (['movie-artwork','episode-rail-load','launch-maintenance'].includes(command)) return '{}';
        return JSON.stringify(viewUpdate({status: status(message)}));
    }
}
