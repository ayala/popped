const catalog = 'https://v3-cinemeta.strem.io';
const tmdbHost = 'https://api.themoviedb.org/3';
const tmdbImages = 'https://image.tmdb.org/t/p/';
const metahub = 'https://images.metahub.space';
const excludedGenres = /^(news|talk|talk[- ]show|game[- ]?show|quiz[- ]show)$/i;
const imdbID = /^tt\d+$/;

function encoded(value) {
    return encodeURIComponent(value).replace(/[!'()*]/g, character =>
        '%' + character.charCodeAt(0).toString(16).toUpperCase());
}

function queryString(fields) {
    return Object.entries(fields).map(([key, value]) =>
        encoded(key) + '=' + encoded(String(value)).replace(/%2C/g, ',')).join('&');
}

function mediaID(value) {
    return typeof value === 'string' && imdbID.test(value);
}

function catalogPage(type, query) {
    const route = 'catalog/' + type + '/' + (query ? 'all/search=' + encoded(query) : 'top') + '.json';
    const response = cachedJSON('stock-catalog-' + keyFor(route), query ? 300 : 900, () => getJSON(catalog + '/' + route));
    return (response.metas || []).filter(item =>
        item.type === type && mediaID(item.id) && item.name &&
        (query || type !== 'series' || !(item.genres || []).some(genre => excludedGenres.test(genre.trim()))));
}

function catalogTitle(media) {
    if (!mediaID(media.id)) throw Error('Cinemeta did not return a usable title ID.');
    const route = media.type + '/' + media.id + '.json';
    return cachedJSON('stock-meta-' + keyFor(route), 3600, () => getJSON(catalog + '/meta/' + route)).meta || {};
}

function tmdbRequest(path, fields = {}) {
    const headers = /^[\da-f]{32}$/i.test(settings.tmdb) ? [] : ['Authorization: Bearer ' + settings.tmdb];
    const query = queryString(fields);
    const authQuery = headers.length ? query : queryString({...fields, api_key: settings.tmdb});
    return {url: tmdbHost + '/' + path + (authQuery ? '?' + authQuery : ''), headers,
        key: 'stock-tmdb-' + keyFor(path + '?' + query)};
}

function beginTMDBRequest(path, fields = {}, age = 3600) {
    if (!settings.tmdb) return null;
    const request = tmdbRequest(path, fields);
    request.file = cacheRoot + '/' + request.key + '.json';
    request.value = parse(fromCache(request.file, age));
    if (request.value !== null) return request;
    try {
        request.job = curlStart(request.url, {headers: request.headers, allowRedirects: false, timeout: 4});
        return request;
    } catch (_) { return null; }
}

function finishTMDBRequest(request) {
    if (!request) return null;
    if (request.value !== null) return request.value;
    try {
        const response = finishTask(request.job);
        if (response.status !== 0) return null;
        const value = parse(text(response.output));
        if (value) write(request.file, JSON.stringify(value));
        return value;
    } catch (_) { return null; }
}

function tmdb(path, fields = {}, age = 3600) {
    return finishTMDBRequest(beginTMDBRequest(path, fields, age));
}

function tmdbExternalIDs(routes) {
    const requests = routes.map(path => {
        const request = tmdbRequest(path);
        request.file = cacheRoot + '/' + request.key + '.json';
        request.value = parse(fromCache(request.file, 86400));
        return request;
    });
    const missing = requests.filter(request => !request.value);
    for (let offset = 0; offset < missing.length; offset += 6) {
        const batch = missing.slice(offset, offset + 6);
        for (const item of batch) {
            try { item.job = curlStart(item.url, {headers: item.headers, allowRedirects: false, timeout: 4}); }
            catch (_) {}
        }
        for (const item of batch) {
            if (!item.job) continue;
            const response = finishTask(item.job);
            if (response.status === 0) {
                item.value = parse(text(response.output));
                if (item.value) write(item.file, JSON.stringify(item.value));
            }
        }
    }
    return requests.map(request => request.value);
}

function imageURL(path, size) {
    return typeof path === 'string' && /^\/[A-Za-z0-9_.-]+\.(jpe?g|png|webp)$/i.test(path) ?
        tmdbImages + size + path : null;
}

function tmdbMatch(media) {
    const mapping = tmdb('find/' + media.id, {external_source: 'imdb_id'});
    return (mapping?.[media.type === 'movie' ? 'movie_results' : 'tv_results'] || [])[0];
}

function catalogImage(url, kind) {
    const components = webURL(url);
    if (!components || unwrap(components.scheme) !== 'https') return null;
    const host = unwrap(components.host);
    const prefix = kind === 'episode' ? '/' : '/' + kind + '/';
    const path = unwrap(components.percentEncodedPath);
    return ((host === 'images.metahub.space' || host === 'live.metahub.space') && path.startsWith(prefix)) ||
        (host === 'image.tmdb.org' && path.startsWith('/t/p/')) ||
        (kind === 'episode' && host === 'episodes.metahub.space') ? href(components) : null;
}

function posterURL(media) {
    return catalogImage(media.poster, 'poster') || (mediaID(media.id) ? metahub + '/poster/small/' + media.id + '/img' : null);
}

function localDate(date) {
    return [date.getFullYear(), date.getMonth() + 1, date.getDate()].map((n, i) => i ? String(n).padStart(2, '0') : n).join('-');
}

function feedFilters(type, feed, page) {
    const filters = {language: 'en-US', page};
    if (type !== 'series') return filters;
    Object.assign(filters, {
        without_genres: '10763,10767', without_keywords: '4325,310294,279883',
        include_adult: 'false', sort_by: feed === 'top_rated' ? 'vote_average.desc' : 'popularity.desc',
    });
    if (feed === 'top_rated') filters['vote_count.gte'] = 200;
    if (feed === 'airing_today' || feed === 'on_the_air') {
        const today = new Date();
        const last = new Date(today);
        if (feed === 'on_the_air') last.setDate(last.getDate() + 6);
        filters.timezone = unwrap($.NSTimeZone.localTimeZone.name);
        filters['air_date.gte'] = localDate(today);
        filters['air_date.lte'] = localDate(last);
    }
    return filters;
}

function alternateFeed(type, feed, requested, size) {
    const route = type === 'movie' ? 'movie/' + feed : 'discover/tv';
    function pageAt(page) {
        const response = tmdb(route, feedFilters(type, feed, page), 900);
        if (!response) throw Error('TMDB couldn’t load this list. Check your API key and try again.');
        return response;
    }
    const first = pageAt(1);
    const total = Math.min(10000, Math.max(0, Number(first.total_results) || 0));
    const page = Math.max(0, Math.min(requested, Math.floor(Math.max(0, total - 1) / size)));
    const start = size * page;
    const end = Math.min(start + size, total);
    const remote = 1 + Math.floor(start / 20);
    let rows = (remote === 1 ? first : pageAt(remote)).results || [];
    if (end > remote * 20) rows = rows.concat(pageAt(remote + 1).results || []);
    const visible = rows.slice(start % 20, start % 20 + end - start).filter(entry => Number.isInteger(entry.id));
    const ids = tmdbExternalIDs(visible.map(entry => (type === 'movie' ? 'movie/' : 'tv/') + entry.id + '/external_ids'));
    const titles = visible.map((entry, index) => {
        const name = entry.title || entry.name;
        if (!name) return null;
        const imdb = ids[index]?.imdb_id;
        if (!mediaID(imdb)) return null;
        return {id: imdb, moviedb_id: entry.id, name, type, poster: imageURL(entry.poster_path, 'w500'),
            releaseInfo: (entry.release_date || entry.first_air_date || '').slice(0, 4), description: entry.overview};
    }).filter(Boolean);
    return {titles, page, total, end};
}

function detailsArtwork(media, matchRequest = null) {
    let detail = {};
    try { detail = catalogTitle(media); } catch (_) {}
    const series = media.type === 'series';
    const route = series ? 'tv' : 'movie';
    const exact = !series && Number(detail.moviedb_id || media.moviedb_id);
    const query = {append_to_response: series ? 'images,credits,content_ratings' : 'images',
        language: 'en-US', include_image_language: 'en,null'};
    let tmdbDetails = exact ? tmdb('movie/' + exact, query) : null;
    let rating = null;
    if (tmdbDetails?.imdb_id !== media.id) tmdbDetails = null;
    if (tmdbDetails?.vote_count) rating = tmdbDetails.vote_average;
    if (!tmdbDetails && settings.tmdb) {
        const match = matchRequest ? finishTMDBRequest(matchRequest)?.tv_results?.[0] : tmdbMatch(media);
        if (match?.id) {
            tmdbDetails = series ? tmdb('tv/' + match.id, query) :
                {images: tmdb(route + '/' + match.id + '/images', {include_image_language: 'en,null'})};
            if (!series && match.vote_count) rating = match.vote_average;
        }
    }
    const images = tmdbDetails?.images || {};
    const portrait = (images.posters || []).filter(item => item.iso_639_1 == null &&
        item.width >= 240 && item.height > 0 && item.width / item.height >= .5 && item.width / item.height <= .85)
        .sort((a, b) => (b.vote_count || 0) - (a.vote_count || 0) || b.width - a.width)
        .map(item => imageURL(item.file_path, 'w780')).filter(Boolean).slice(0, 3);
    const logos = (images.logos || []).filter(item => item.iso_639_1 === 'en' || item.iso_639_1 == null);
    const logo = imageURL((logos.find(item => item.iso_639_1 === 'en') || logos[0])?.file_path, 'w500');
    const fallbackLogo = metahub + '/logo/medium/' + media.id + '/img';
    const brand = (tmdbDetails?.networks || []).concat(tmdbDetails?.production_companies || [])
        .find(candidate => candidate.logo_path);
    const studio = imageURL(brand?.logo_path, 'w500');
    const local = cachedImages([portrait[0], logo || fallbackLogo, studio]);
    let poster = local[portrait[0]] || null;
    if (!poster && portrait.length > 1) {
        const alternatives = cachedImages(portrait.slice(1));
        poster = portrait.slice(1).map(url => alternatives[url]).find(Boolean) || null;
    }
    const pickedLogo = local[logo || fallbackLogo] || (logo ? cachedImages([fallbackLogo])[fallbackLogo] : null);
    return {poster, logo: pickedLogo, imdb: Number(detail.imdbRating || media.imdbRating), rating,
        genres: detail.genres || tmdbDetails?.genres?.map(genre => genre.name) || media.genres || [],
        cast: tmdbDetails?.credits?.cast?.map(actor => actor.name) || detail.cast || [],
        network: brand?.name, studio: local[studio],
        tvRating: tmdbDetails?.content_ratings?.results?.find(entry => entry.iso_3166_1 === 'US')?.rating};
}

function addonAddress(manifest, type, id) {
    const url = webURL(manifest.replace(/^stremio:\/\//i, 'https://'));
    if (!url) throw Error('Enter a Stremio add-on manifest in Configure Workflow.');
    const path = unwrap(url.percentEncodedPath).replace(/\/manifest\.json$|\/$/g, '');
    url.fragment = $();
    url.percentEncodedPath = path + (id ? '/stream/' + type + '/' + encoded(id).replace(/%3A/g, ':') + '.json' : '/manifest.json');
    return href(url);
}

function directStreams(media, episode) {
    const endpoint = addonAddress(settings.manifest, media.type, episode?.id || media.id);
    const validation = 'stock-addon-' + keyFor(addonAddress(settings.manifest, media.type));
    cachedJSON(validation, 300, () => {
        const result = getJSON(addonAddress(settings.manifest, media.type), {timeout: 6});
        if (!result.id) throw Error('The add-on URL did not return a Stremio manifest.');
        return true;
    });
    const response = getJSON(endpoint, {timeout: 10});
    return (response.streams || []).filter(stream =>
        webURL(stream.url) && !Object.keys(stream.headers || {}).length &&
        !Object.keys(stream.behaviorHints?.proxyHeaders?.request || {}).length &&
        !Object.keys(stream.behaviorHints?.proxyHeaders?.response || {}).length);
}

function release(media) {
    return media.type === 'series' ? (media.releaseInfo || '').replace(/^(\d{4})\s*[-–—−](?:\s*present)?$/, '$1') : (media.releaseInfo || '');
}

function episodeCode(episode) {
    return 'S' + String(episode.season).padStart(2, '0') + 'E' + String(episode.number).padStart(2, '0');
}

function episodeDay(episode) {
    return (episode.released || episode.firstAired || '').slice(0, 10);
}

function episodeList(media) {
    return (catalogTitle(media).videos || []).map(item => ({...item, number: item.number ?? item.episode}))
        .filter(item => Number.isInteger(item.season) && item.season > 0 && Number.isInteger(item.number) && item.id)
        .sort((a, b) => a.season - b.season || a.number - b.number);
}

function beginEpisodeRuntime(media, episode) {
    if (!settings.tmdb || !episode) return null;
    const id = tmdbMatch(media)?.id;
    return id ? beginTMDBRequest('tv/' + id + '/season/' + episode.season) : null;
}

function finishEpisodeRuntime(request, episode) {
    const season = finishTMDBRequest(request);
    return season?.episodes?.find(item => item.episode_number === episode.number)?.runtime || null;
}

function trailerURL(media) {
    const detail = catalogTitle(media);
    const candidates = (detail.trailers || []).filter(item => item.type?.toLowerCase() === 'trailer').map(item => item.source)
        .concat((detail.trailerStreams || []).map(item => item.ytId));
    const fallback = () => 'https://www.youtube.com/results?search_query=' +
        encoded([media.name, release(media).match(/\b\d{4}\b/)?.[0], 'trailer'].filter(Boolean).join(' '));
    let key = candidates.find(value => /^[\w-]{11}$/.test(value || ''));
    if (!key && settings.tmdb) {
        const id = tmdbMatch(media)?.id;
        const videos = id ? tmdb('movie/' + id + '/videos')?.results || [] : [];
        const matches = videos.filter(item => item.site?.toLowerCase() === 'youtube' &&
            item.type?.toLowerCase() === 'trailer' && /^[\w-]{11}$/.test(item.key || ''));
        key = (matches.find(item => item.official) || matches[0])?.key;
    }
    return key ? 'https://www.youtube.com/watch?v=' + key : fallback();
}
