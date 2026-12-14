ObjC.import('CoreText');

const ticketAge = 600;

function safeLabel(value, limit = 200) {
    return typeof value === 'string' ? value.replace(/(?:[a-z][a-z0-9+.-]*:\/\/|www\.)\S+/gi, '')
        .split(/\s+/).filter(Boolean).join(' ').slice(0, limit) : '';
}

function descriptors(stream) {
    const hint = safeLabel(stream.behaviorHints?.filename, 255);
    const label = [stream.name, stream.title, stream.description].map(safeLabelValue).find(Boolean) || 'Direct stream';
    const detail = [stream.description, stream.title].map(safeLabelValue).find(value => value && value !== label) || '';
    const all = [label, hint, detail].join(' ');
    const resolution = all.match(/\b(?:(?:4320|2160|1440|1080|720|576|480|360)[pр]|1080i|8k|4k|uhd)\b/i)?.[0]
        ?.toLowerCase().replace('р','p');
    const range = all.match(/\bhdr[ ._-]*10(?:\+|[ ._-]*plus)(?!\w)|\bhdr[ ._-]*10\b|\b(?:hdr|hlg|sdr)\b/i)?.[0]
        ?.toUpperCase().replace(/PLUS/g,'+').replace(/[^A-Z0-9+]/g,'');
    const mode = all.match(/(?:^|[^a-z0-9])((?:hdtv|web[ ._-]*(?:dl|rip)|telesync|hd[ ._-]*ts|ts(?=[._-]+\w)|(?:hd[ ._-]*)?cam(?:[ ._-]*rip)?))(?![a-z0-9])/i)?.[1];
    const modeName = mode && ({
        hdtv: 'HDTV', webdl: 'WEB-DL', webrip: 'WEBRip', telesync: 'Telesync', hdts: 'Telesync', ts: 'Telesync',
    })[mode.toLowerCase().replace(/[^a-z]/g, '')];
    const quality = [
        ({'4320p':'8K','8k':'8K','2160p':'4K','4k':'4K','uhd':'4K'})[resolution] || resolution ||
            (/\b(?:uhd|ultra[ ._-]+hd)\b/i.test(all) ? '4K' : ''),
        /\b(?:dolby[ ._-]+vision|dovi|dvhe|dv)\b/i.test(all) && 'Dolby Vision',
        range, mode && (modeName || 'CAM'),
        /\bdts[: ._-]+x\b/i.test(all) ? 'DTS:X' : /\bdts\b/i.test(all) && 'DTS',
        /\bblu[ ._-]?ray\b/i.test(all) && 'Blu-ray',
        /\bdvd(?:[ ._-]*(?:rip|remux|video|iso|r))?\b/i.test(all) && 'DVD',
        /\bbd[ ._-]?rip\b/i.test(all) && 'BDRip',
        /\bremux\b/i.test(all) && 'Remux',
        /\btrue[ ._-]?hd\b/i.test(all) && 'Dolby TrueHD',
        /\batmos\b/i.test(all) && 'Dolby Atmos',
        /\bimax[ ._-]+enhanced\b/i.test(all) && 'IMAX Enhanced',
        /\bthx\b/i.test(all) && 'THX',
    ].filter(Boolean).join(' · ') || 'Unknown';
    const size = [stream.description, stream.title, stream.name].map(safeLabelValue).map(value =>
        value.match(/(\d+(?:[.,]\d+)?)\s*([kmgt]i?b)\b/i)).find(Boolean);
    const seeds = detail.match(/(?:👤|👥|🧍)\s*(\d[\d,.]*)/u)?.[1] || '';
    const flags = detail.match(/[\u{1F1E6}-\u{1F1FF}]{2}/gu) || [];
    const languages = Array.from(new Set(flags.map(flag => String.fromCharCode(...Array.from(flag, char => char.codePointAt(0) - 0x1f1e6 + 65)))));
    const filename = (hint || detail.split(/👤|👥|🧍|💾|📦|⚙|[\u{1F1E6}-\u{1F1FF}]{2}/u)[0])
        .replace(/\s*[/|]+\s*/g, ' · ').trim();
    const primary = filename === quality ? '' : filename;
    return {quality, filename: primary, size: size ? size[1] + ' ' + size[2].toUpperCase() : '', seeds, languages};
}
function safeLabelValue(value) { return safeLabel(value, 1000); }

const icons = {'4K':'4k','Dolby Vision':'dolby-vision','Blu-ray':'blu-ray',DVD:'dvd','Dolby Atmos':'atmos',
    'Dolby TrueHD':'truehd','DTS:X':'dts-x',DTS:'dts','HDR10+':'hdr10-plus','HDR10':'hdr10',HDR:'hdr',
    HLG:'hlg',SDR:'sdr','WEB-DL':'web-dl',WEBRip:'web-rip',HDTV:'hdtv',Telesync:'telesync',CAM:'cam',
    BDRip:'bd-rip',Remux:'remux','IMAX Enhanced':'imax-enhanced',THX:'thx',Unknown:'unknown',
    '1440p':'1440p','1080p':'1080p','720p':'720p','576p':'576p','480p':'480p','360p':'360p'};

function sourceStrip(width, height, key, draw) {
    const path = cacheRoot + '/stock-source-v2-' + keyFor(key) + '.png';
    if (exists(path)) return path;
    directory(cacheRoot);
    const canvas = $.CGBitmapContextCreate(null, width * 2, height * 2, 8, 0,
        $.CGColorSpaceCreateWithName($.kCGColorSpaceSRGB), 1);
    $.CGContextScaleCTM(canvas, 2, 2);
    $.CGContextSetInterpolationQuality(canvas, $.kCGInterpolationHigh);
    draw(canvas);
    const bitmap = $.NSBitmapImageRep.alloc.initWithCGImage($.CGBitmapContextCreateImage(canvas));
    const bytes = bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
    return !nil(bytes) && bytes.writeToFileAtomically(path, true) ? path : null;
}

function sourceText(value, font, alpha = 1) {
    return $.CTLineCreateWithAttributedString($.CFAttributedStringCreate(null, $(value),
        $({NSFont: font, NSColor: $.NSColor.whiteColor.colorWithAlphaComponent(alpha)})));
}

function inkBounds(line) {
    return $.CTLineGetBoundsWithOptions(line, 1 << 3); // Use glyph path bounds.
}

function drawSourceText(canvas, line, bounds, left, center) {
    $.CGContextSetTextPosition(canvas, left - bounds.origin.x, center - bounds.origin.y - bounds.size.height / 2);
    $.CTLineDraw(line, canvas);
}

function assetPixels(path) {
    const image = $.NSImage.alloc.initWithContentsOfFile(path);
    if (nil(image)) return null;
    return image.CGImageForProposedRectContextHints(undefined, undefined, undefined);
}

const fullHeightMarks = new Set(['4K', 'Dolby Vision', 'HDR', 'Blu-ray', 'DVD', 'Dolby Atmos',
    'Dolby TrueHD', 'DTS', 'DTS:X', 'IMAX Enhanced', 'THX']);

function qualityArtwork(quality) {
    if (!quality.split(' · ').some(token => icons[token])) return null;
    const width = 342, height = 20;
    const font = $.NSFont.systemFontOfSizeWeight(13, $.NSFontWeightSemibold);
    const label = value => {
        const line = sourceText(value, font);
        return {line, width: Math.ceil($.CTLineGetTypographicBounds(line, null, null, null))};
    };
    return sourceStrip(width, height, 'quality-' + quality, canvas => {
        const items = [];
        let plain = [];
        const flush = () => {
            if (plain.length) items.push(label(plain.join(' · ')));
            plain = [];
        };
        for (const token of quality.split(' · ')) {
            const asset = icons[token];
            const image = asset && assetPixels(assets + '/Formats/' + asset + '.png');
            if (!image) {
                plain.push(token);
                continue;
            }
            flush();
            const sourceHeight = Number($.CGImageGetHeight(image));
            let markHeight = height, offset = 0;
            if (token === '4K') markHeight = 22;
            else if (token === 'HDR') offset = -.5;
            else if (!fullHeightMarks.has(token)) {
                // The badge sheet has a common cap height with extra room for descenders.
                markHeight = 11 * sourceHeight / 187;
                offset = -.5 - (markHeight - 11) / 2;
            } else if (token === 'Dolby TrueHD') offset = -1.5;
            else if (token === 'Blu-ray' || token === 'DVD') {
                markHeight = 18.75;
                offset = -1.41;
            }
            items.push({image, width: markHeight * Number($.CGImageGetWidth(image)) / sourceHeight, markHeight, offset});
        }
        flush();
        const gap = (left, right) => left.image && right.image ? 9 : 7;
        const stripWidth = strip => strip.reduce((sum, item, index) =>
            sum + item.width + (index ? gap(strip[index - 1], item) : 0), 0);
        const count = items.length;
        if (stripWidth(items) > width) {
            while (items.length) {
                items.pop();
                const overflow = label('+' + (count - items.length));
                if (stripWidth([...items, overflow]) <= width) {
                    items.push(overflow);
                    break;
                }
            }
        }
        let x = 0;
        items.forEach((item, index) => {
            if (index) x += gap(items[index - 1], item);
            if (item.image) {
                $.CGContextDrawImage(canvas, $.NSMakeRect(x, (height - item.markHeight) / 2 + item.offset,
                    item.width, item.markHeight), item.image);
            } else {
                const ink = inkBounds(item.line);
                drawSourceText(canvas, item.line, ink, x + ink.origin.x, height / 2);
            }
            x += item.width;
        });
    });
}

function metadataArtwork(size, seeds, codes) {
    if (!size && !seeds && !codes.length) return null;
    const height = 17, center = height / 2 + 1;
    const metricFont = $.NSFont.systemFontOfSize(13);
    const pillFont = $.NSFont.monospacedSystemFontOfSizeWeight(9, $.NSFontWeightMedium);
    return sourceStrip(390, height, 'metadata-' + [size, seeds, ...codes].join('|'), canvas => {
        let x = 0;
        const separator = () => {
            if (x <= 0) return;
            $.CGContextSetRGBFillColor(canvas, 1, 1, 1, .35);
            $.CGContextFillEllipseInRect(canvas, $.NSMakeRect(x + 7.5, center - 2.5, 5, 5));
            x += 20;
        };
        const metric = (value, icon, maximum) => {
            if (!value) return;
            separator();
            const image = assetPixels(assets + '/' + icon + '.svg');
            if (image) {
                $.CGContextDrawImage(canvas, $.NSMakeRect(x - 1, center - 6, 12, 12), image);
                x += 14;
            }
            const line = sourceText(value, metricFont, .9);
            const fitted = $.CTLineCreateTruncatedLine(line, maximum, 1, sourceText('…', metricFont, .9)) || line;
            const ink = inkBounds(fitted);
            drawSourceText(canvas, fitted, ink, x, center);
            x += ink.size.width;
        };
        metric(size, 'save', 80);
        metric(seeds, 'user', 60);
        if (!codes.length) return;
        separator();
        const visible = codes.length <= 8 ? codes : [...codes.slice(0, 7), '+' + (codes.length - 7)];
        for (const code of visible) {
            const line = sourceText(code, pillFont, .9);
            const ink = inkBounds(line);
            const overflow = code.startsWith('+');
            const pillHeight = overflow ? 13 : 13.5;
            const width = overflow ? 21 : ink.size.width + pillHeight - ink.size.height;
            const radius = overflow ? 3 : 2;
            const rect = $.NSMakeRect(x, center - pillHeight / 2, width, pillHeight);
            const shape = $.CGPathCreateWithRoundedRect(rect, radius, radius, null);
            $.CGContextSetRGBFillColor(canvas, 1, 1, 1, .14);
            $.CGContextAddPath(canvas, shape);
            $.CGContextFillPath(canvas);
            drawSourceText(canvas, line, ink, x + (width - ink.size.width) / 2, center);
            x += width + 3;
        }
    });
}

function streamTicket(token) {
    if (!/^[a-f0-9-]{36}$/i.test(token || '')) throw Error('Select a stream again.');
    const fields = fromCache(cacheRoot + '/stock-ticket-' + token, ticketAge);
    const ticket = parse(fields);
    if (!ticket || !webURL(ticket.url)) throw Error('The stream link expired. Refresh the Sources list.');
    return ticket;
}

function streamRows(media, episode, session) {
    const rows = directStreams(media, episode).map(stream => {
        const uid = unique();
        const info = descriptors(stream);
        const sourceKey = keyFor(media.id + '\n' + (episode?.id || '') + '\n' + stream.url);
        write(cacheRoot + '/stock-ticket-' + uid, JSON.stringify({url: stream.url, media, episode, sourceKey}));
        return {uid, sourceUID: uid, sourceKey, play: uid, alternate: uid, copy: uid,
            'streamFilename.text': info.filename, 'streamSize.text': info.size, 'streamUsers.text': info.seeds,
            qualityName: info.quality, languageCodes: info.languages.join(' ')};
    });
    setState(session, 'sources', rows);
    return rows;
}

function nativeRow(row, download, accent) {
    let quality;
    let metadata;
    const codes = row.languageCodes.split(' ').filter(Boolean);
    const seeds = row['streamUsers.text'];
    const size = row['streamSize.text'];
    const accessibility = [size, seeds && seeds + ' seeders', codes.join(', ')].filter(Boolean).join(' · ');
    try {
        quality = qualityArtwork(row.qualityName);
        metadata = metadataArtwork(size, seeds, codes);
    } catch (_) {}
    const value = {...row, 'streamAccent.background': accent, 'streamName.text': quality ? '' : row.qualityName,
        'streamQualityArtwork.opacity': quality ? 1 : 0, 'streamQualityArtwork.image': fileImage(quality),
        'streamQualityArtwork.tooltip': quality ? row.qualityName : '',
        'streamQualityArtwork.accessibility': {label: quality ? row.qualityName : ''},
        'streamMetadataArtwork.image': fileImage(metadata), 'streamMetadataArtwork.accessibility': {label: accessibility},
        'streamMetadataArtwork.tooltip': codes.length > 8 ? codes.slice(7).join(', ') : ''};
    if (!download) return value;
    Object.assign(value, {'streamDownloadButton.image': {...fileImage('source-cancel.svg'), size: {width: 20, height: 20}},
        'streamDownloadButton.tooltip': 'Cancel download', 'streamDownloadButton.accessibility': {label: 'Cancel download'}});
    const received = stat(download.part)?.size || 0;
    const expected = contentLength(download);
    const percent = expected ? Math.min(99, Math.floor(received * 100 / expected)) : 0;
    if (percent > 0) {
        value['streamDownloadTrack.opacity'] = 1;
        value['streamDownloadState.text'] = String(percent);
        value['streamDownloadState.opacity'] = Math.max(0, Math.min(1, (98 - percent) / 6));
        value['streamDownloadFill.image'] = fileImage(downloadFill(percent));
    }
    return value;
}

function openStream(command, token) {
    const ticket = streamTicket(token);
    if (command === 'copy') {
        copyURL(ticket.url);
        return viewUpdate({status: status('Stream URL copied.')});
    }
    const player = command === 'alternate' ? settings.alternate : settings.player;
    if (!player) throw Error('Configure an alternate player first.');
    localAction(ticket.url, player);
    updateHistory(history => {
        history.recent = [{media: ticket.media, episode: ticket.episode, playedAt: cocoaDate()},
            ...history.recent.filter(item => item.media.id !== ticket.media.id)].slice(0, 30);
    });
    return {finish: {}};
}
