function status(text = '') {
    return {text, hidden: !text, constraints: {region: 'bottom', size: {height: text ? 34 : 1}}};
}

function history() {
    return parse(read(dataRoot + '/history.json'), {recent: [], watched: {}});
}
function withFileLock(lock, action) {
    const deadline = Date.now() + 1500;
    while (!files.createDirectoryAtPathWithIntermediateDirectoriesAttributesError(
        lock, false, $({NSFilePosixPermissions: 0o700}), null)) {
        const info = stat(lock);
        if (info && Date.now() / 1000 - info.time > 15) erase(lock);
        else if (Date.now() >= deadline) throw Error('Could not lock Popped’s local data.');
        else $.NSThread.sleepForTimeInterval(.03);
    }
    try {
        return action();
    } finally {
        erase(lock);
    }
}
function updateHistory(change) {
    directory(dataRoot);
    const path = dataRoot + '/history.json';
    withFileLock(dataRoot + '/stock-history.lock', () => {
        const state = history();
        change(state);
        if (!write(path, JSON.stringify(state))) throw Error('Could not save watch history.');
    });
}
function cocoaDate() { return Date.now() / 1000 - 978307200; }

function setState(session, name, value) {
    write(cacheRoot + '/stock-session-' + session + '-' + name + '.json', JSON.stringify(value));
}
function state(session, name, fallback = null) {
    return parse(read(cacheRoot + '/stock-session-' + session + '-' + name + '.json'), fallback);
}

function ratings(tmdbScore, imdbScore, series = false) {
    const scores = [['tmdbScore', 'TMDB', tmdbScore], ['imdbScore', 'IMDb', imdbScore]]
        .filter(([, , value]) => Number.isFinite(value) && value >= .1 && value <= 10);
    const visible = scores.length > 0;
    const output = {tmdbScore: {hidden: true}, imdbScore: {hidden: true}};
    scores.forEach(([id, name, value], index) => {
        output[id] = {hidden: false, text: name + ' ' + value.toFixed(1),
            constraints: {position: 'topleft', size: {width: 75, height: 24}, insets: {left: index * 83}}};
    });
    output.movieRatings = {hidden: !visible, constraints: {position: 'top', insets: {top: 8},
        size: {width: Math.max(1, scores.length * 83 - 8), height: 24}}};
    output.movieHeader = {constraints: {position: 'top', stretch: 'horizontal', size: {height: visible ? 172 : 140}}};
    output.movieIdentity = {hidden: series, constraints: {position: 'bottom', stretch: 'horizontal',
        insets: {left: 40, right: 40, bottom: 52}, size: {height: visible ? 228 : 196}}};
    return output;
}

function movieArtFields(media, artwork, series, layout, awaitingArtwork = false) {
    const color = artwork?.color || '#1B2224';
    const poster = artwork?.poster;
    const logo = artwork?.logo;
    const logoImage = fileImage(fadedArtwork(logo, 120));
    const background = {movieSurface: {hidden: false, background: color + (poster ? '61' : '40')},
        moviePanel: {hidden: false, background: color + (poster ? (series ? 'FF' : '5A') : '3A')},
        moviePoster: {image: fileImage(series ? poster : fadedArtwork(poster))},
        detailBackFrost: {image: fileImage(backButtonFrost(poster, layout, series))}};
    if (series) {
        const facts = ['TV Show', ...(artwork?.genres || media.genres || []).slice(0, 2)].join(' · ');
        const aspect = artwork?.logoAspect || 3.3;
        const width = Math.max(1, Math.floor(Math.min(220, 65 * aspect)));
        return {...background, seriesPreviewWash: {image: fileImage(seriesIdentityWash(color))},
            seriesPreviewLogo: {hidden: !logo, image: logoImage,
            accessibility: {label: media.name}, constraints: {position: 'bottomleft', size: {width, height: Math.max(1, Math.floor(Math.min(65, width / aspect)))}}},
        seriesPreviewName: {text: media.name, hidden: !!logo},
        seriesPreviewFacts: {text: facts, constraints: {region: 'left', size: {width: Math.min(306, measure(facts, 13) + 2)}, insets: {right: 8}}},
        seriesPreviewRating: {text: artwork?.tvRating || ''}, seriesPreviewRatingBadge: {hidden: !artwork?.tvRating},
        seriesCastLine: {hidden: !artwork?.cast?.length}, seriesPreviewCast: {text: (artwork?.cast || []).slice(0, 3).join(', ')},
        seriesStudioLogo: {hidden: !artwork?.studio,
            image: fileImage(artwork?.studio),
            accessibility: {label: artwork?.network || 'Studio'}, tooltip: artwork?.network || ''}};
    }
    return {...background, ...ratings(artwork?.rating, artwork?.imdb), movieTitle: {text: awaitingArtwork || logo ? '' : media.name, hidden: awaitingArtwork || !!logo},
        movieLogo: {hidden: !logo, image: logoImage, accessibility: {label: media.name},
            constraints: logoFrame(layout, artwork?.logoAspect)}};
}

function titleArtKey(media) {
    return cacheRoot + '/stock-title-art-v4-' + (settings.tmdb ? 'tmdb-' : 'catalog-') + media.type + '-' + media.id + '.json';
}

function cachedTitleArt(media) {
    const artwork = parse(fromCache(titleArtKey(media), 86400));
    if (!artwork || ![artwork.poster, artwork.logo, artwork.studio].filter(Boolean).every(exists)) return null;
    return artwork;
}

function titleArt(media, matchRequest = null) {
    const cached = cachedTitleArt(media);
    if (cached) {
        if (matchRequest) finishTMDBRequest(matchRequest);
        return cached;
    }
    const artwork = detailsArtwork(media, matchRequest);
    const poster = composePortrait(artwork.poster);
    if (poster) Object.assign(artwork, {poster: poster.path, color: poster.color});
    const series = media.type === 'series';
    const logo = normalizeLogo(artwork.logo, series);
    if (series) artwork.studio = normalizeLogo(artwork.studio, true)?.path || null;
    artwork.logo = logo?.path || null;
    artwork.logoAspect = logo?.aspect;
    if (artwork.poster || artwork.logo) write(titleArtKey(media), JSON.stringify(artwork));
    return artwork;
}

function stillPath(episode) {
    const url = catalogImage(episode?.thumbnail, 'episode');
    const result = url ? cachedImages([url])[url] : null;
    if (result || !settings.tmdb || !Number.isInteger(episode?.tvdb_id)) return result;
    const found = tmdb('find/' + episode.tvdb_id, {external_source: 'tvdb_id'})?.tv_episode_results || [];
    const match = found.find(item => item.season_number === episode.season && item.episode_number === episode.number);
    const fallback = imageURL(match?.still_path, 'original');
    return fallback ? cachedImages([fallback])[fallback] : null;
}

function synopsis(episode, layout) {
    const summary = episode?.overview || episode?.description || '';
    const words = summary.trim().split(/\s+/);
    const ids = {episodePreviewSummary: {tooltip: summary}};
    for (let line = 0; line < 5; line++) {
        let value = words.shift() || '';
        if (line < 4) {
            while (words.length && measure(value + ' ' + words[0], 13) < textWidth(layout) - 2) value += ' ' + words.shift();
        } else if (words.length) value += ' ' + words.join(' ');
        ids['episodeSynopsisLine' + line] = {text: value};
    }
    return ids;
}

function episodeThumbnail(still, layout, zoom) {
    if (!still) return {resize: 'centre', image: {type: 'symbol', src: 'play.rectangle', size: {width: 54}}};
    const composed = episodeStillArtwork(still, layout, zoom);
    return {resize: composed ? 'fit' : 'fill', image: fileImage(composed || still)};
}

function episodeFields(episode, layout, still, runtime, zoom) {
    const date = episode ? episodeDay(episode) : '';
    const parts = /^(\d{4})-(\d\d)-(\d\d)$/.exec(date);
    const month = parts && Number(parts[2]) > 0 && Number(parts[2]) <= 12 ?
        ['JAN','FEB','MAR','APR','MAY','JUN','JUL','AUG','SEP','OCT','NOV','DEC'][Number(parts[2]) - 1] : '';
    const show = !!(month || runtime);
    return {episodeThumb: episodeThumbnail(still, layout, zoom),
    episodePreviewTitle: {text: episode?.name || 'Select an episode'}, episodePreviewFacts: {text: episode ? 'EPISODE ' + episode.number : ''},
    episodeReleaseCard: {hidden: !show, constraints: {region: 'left', size: {width: show ? 125 : 1},
        insets: {left: 16, right: show ? 32 : 0, top: 16, bottom: 16}}},
    episodeReleaseLabel: {hidden: !month, tooltip: date},
    episodeReleaseDate: {hidden: !month, constraints: {region: 'top', size: {height: month ? 86 : 1}, insets: {top: month ? 15 : 0}}},
    episodeReleaseMonth: {text: month}, episodeReleaseDay: {text: month ? String(Number(parts[3])) : ''},
    episodeRuntimeRow: {hidden: !runtime, constraints: {region: month ? 'bottom' : 'centre', size: {height: 54}}},
    episodeRuntime: {text: runtime ? runtime + 'm' : ''}, ...synopsis(episode, layout)};
}

function episodeRows(episodes, selectedID) {
    const watched = history().watched;
    return dataList(episodes.map((episode, index) => {
        const facts = [episodeCode(episode), episodeDay(episode)].filter(Boolean).join(' · ');
        return {uid: episode.id, entry: JSON.stringify(episode), first: index === 0 ? 'true' : 'false',
            watched: watched[episode.id] == null ? 'false' : 'true', 'episodeName.text': episode.name || '',
            'episodeNumber.text': facts, 'episodeMark.hidden': watched[episode.id] == null,
            'episodeName.tooltip': episodeCode(episode) + ' · ' + (episode.name || '') +
                (watched[episode.id] == null ? '' : ' · Watched')};
    }), selectedID);
}

function htmlText(value) { return (value || '').replace(/[&<>]/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;'}[c])); }
function episodeRail(session, episodes, selectedID, layout, art, animate = false) {
    if (!episodes.length) return null;
    const rows = episodeRows(episodes, selectedID).data.src;
    const watching = read(assets + '/episode-watched.svg') || '✓';
    const cells = rows.map((row, index) =>
        '<div id=ep' + index + ' data-index=' + index + ' class=episode role=option aria-selected=false>' +
        (row.watched === 'true' ? '<span class=watched role=img aria-label=Watched>' + watching + '</span>' : '') +
        htmlText(row['episodeName.text']) + '<small>' + htmlText(row['episodeNumber.text']) + '</small></div>').join('');
    const template = read(assets + '/episode-rail.html');
    if (!template) return null;
    const frost = episodeFrost(art?.poster);
    const soundFile = settings.sound ? $.NSData.dataWithContentsOfFile(assets + '/episode-selection-tick.wav') : null;
    const sound = !nil(soundFile) ? 'data:audio/wav;base64,' + unwrap(soundFile.base64EncodedStringWithOptions(0)) : '';
    const tokens = {
        COLOR: art?.color || '#1B2224', POSTER: art?.poster ? encoded(art.poster.split('/').pop()) : '',
        FROST: frost ? encoded(frost.split('/').pop()) : '', HEIGHT: String(railRows(layout, rows.length) * 56 - 3),
        COUNT: rows.length + (rows.length === 1 ? ' episode' : ' episodes'),
        SELECTED: String(Math.max(0, rows.findIndex(row => row.uid === selectedID))), ROWS: cells,
        DEBOUNCE: '85', SOUND: sound, ARTFADE: animate ? 'fade-poster' : '',
    };
    const document = template.replace(/@([A-Z]+)@/g, (_, token) => tokens[token] ?? '');
    const name = 'stock-rail-' + session + '-' + keyFor(document) + '.html';
    if (!write(cacheRoot + '/' + name, document)) return null;
    setState(session, 'rail', name);
    setState(session, 'rail-revision', null);
    return {src: cacheRoot + '/' + name, hidden: false, opacity: 0};
}

function seasonPicker(fields, zoom) {
    const [seasonList, selected, , still, layer] = fields;
    const seasons = parse(seasonList, []);
    if (!seasons.length) return {};
    const streams = layer === 'streams';
    const width = seasonWidths[zoom];
    const height = Math.min(5, seasons.length) * 42 + Math.max(0, Math.min(5, seasons.length) - 1) * 3 + 10;
    return viewUpdate({
        seasonOverlay: {hidden: false},
        seasonMenu: {constraints: {position: 'topright', size: {width, height}, insets: {top: 59}}},
        seasonMenuFrost: {background: streams ? '#484848' : '#696863',
            image: fileImage(streams ? null : seasonFrost(still, geometry(zoom), width, height))},
        seasonControl: seasonControl(zoom, true),
        seasonChoices: {...dataList(seasons.map(number => ({uid: String(number), number: String(number),
            'seasonChoiceText.text': 'Season ' + number})), selected), focus: true,
            constraints: {region: 'left', size: {width: width + 7}}},
    }, {seasonOpen: 'true', activeSeasonChoice: selected});
}
