function downloadPulse() {
    return {src: 'run', args: ['ui', 'download-progress', '{var:session}', '{var:downloadRevision}'],
        now: true, interval: .4};
}
function downloadRoot() {
    return cacheRoot + '/stock-downloads';
}
function downloadPath(job) {
    return downloadRoot() + '/' + job + '.json';
}
function jobs() {
    const root = downloadRoot();
    if (!exists(root)) return [];
    const list = ObjC.deepUnwrap(files.contentsOfDirectoryAtPathError(root, null)) || [];
    return list.filter(file => /^[a-f0-9-]{36}\.json$/i.test(file))
        .map(file => parse(fromCache(root + '/' + file, 90000))).filter(Boolean);
}
function contentLength(job) {
    const headers = read(job.headers) || '';
    const blocks = headers.split(/\r?\n\r?\n/).filter(block => /^HTTP\//.test(block));
    return Number(blocks.at(-1)?.match(/^content-length:\s*(\d+)\s*$/im)?.[1]) || 0;
}
function currentTransfers() { return Object.fromEntries(jobs().filter(job => !job.result).map(job => [job.sourceKey, job])); }

function prepareDownload(fields, session, toggle) {
    const ticket = streamTicket(fields[0]);
    const current = currentTransfers()[ticket.sourceKey];
    if (current) {
        if (toggle) write(current.cancel, '');
        return {variables: {downloadJob: ''}};
    }
    const key = unique();
    const root = downloadRoot() + '/' + key;
    const job = {key, session, sourceKey: ticket.sourceKey, token: fields[0], started: Date.now(),
        part: root + '.part', headers: root + '.headers', cancel: root + '.cancel'};
    write(downloadPath(key), JSON.stringify(job));
    return {variables: {downloadJob: key}, pulse: downloadPulse()};
}

function sniffContainer(path) {
    const handle = $.NSFileHandle.fileHandleForReadingAtPath(path);
    if (nil(handle)) return null;
    const data = handle.readDataOfLength(32);
    handle.closeFile;
    // Base64 is used only to read the binary prefix through the Objective-C bridge.
    const encoded = unwrap(data.base64EncodedStringWithOptions(0));
    const prefix = base64Bytes(encoded);
    const tag = String.fromCharCode(...prefix);
    if (prefix[0] === 0x1a && prefix[1] === 0x45 && prefix[2] === 0xdf && prefix[3] === 0xa3) return 'mkv';
    if (tag.slice(4, 8) === 'ftyp') return 'mp4';
    if (tag.startsWith('RIFF') && tag.slice(8, 12) === 'AVI ') return 'avi';
    if (tag.startsWith('OggS')) return 'ogv';
    if (prefix[0] === 0x47) return 'ts';
    return null;
}

function downloadName(job, suggested, url) {
    const blocks = (read(job.headers) || '').split(/\r?\n\r?\n/).filter(block => /^HTTP\//.test(block));
    const headers = blocks.at(-1) || '';
    const mime = headers.match(/^Content-Type:\s*([^;\r\n]+)(?:;[^\r\n]*)?$/im)?.[1]?.toLowerCase() || '';
    const disposition = headers.match(/^Content-Disposition:[^\r\n]*filename="?([^"\r\n;]+)/im)?.[1];
    const remote = unwrap(webURL(url).URL.lastPathComponent);
    const extensions = ['mp4','mkv','webm','mov','m4v','avi','ts','mpeg','mpg','ogv','wmv','flv'];
    if ([disposition, remote].some(value => /\.(?:m3u8?|mpd)$/i.test(value || '')) ||
        /mpegurl|dash\+xml|text\/html/i.test(mime)) throw Error('This source doesn’t provide a direct video file.');
    const signature = sniffContainer(job.part);
    if (!signature && !mime.startsWith('video/')) throw Error('This source doesn’t provide a direct video file.');
    const listed = [disposition, remote, suggested].filter(Boolean)
        .map(value => value.split(/[\\/]/).at(-1).replace(/[\x00-\x1f\x7f:]/g, '').trim())
        .find(value => extensions.includes(value.split('.').at(-1).toLowerCase()));
    return listed || 'Video.' + (signature || {'video/quicktime': 'mov', 'video/webm': 'webm'}[mime] || 'mp4');
}

function downloadFile(fields, session) {
    const key = fields[2];
    if (!/^[a-f0-9-]{36}$/i.test(key || '')) return {};
    const path = downloadPath(key);
    const job = parse(read(path));
    if (!job || job.session !== session || job.token !== fields[0] || job.result || job.running) return {};
    const ticket = streamTicket(fields[0]);
    job.running = true;
    write(path, JSON.stringify(job));
    let result;
    try {
        if (exists(job.cancel)) throw Error('Download canceled.');
        const transfer = curlStart(ticket.url, {timeout: 14400, limit: 0, output: job.part, headerFile: job.headers});
        while (transfer.task.running) {
            if (exists(job.cancel)) { transfer.task.terminate; break; }
            $.NSThread.sleepForTimeInterval(.12);
        }
        if (exists(job.cancel)) {
            transfer.task.waitUntilExit;
            throw Error('Download canceled.');
        }
        if (finishTask(transfer).status !== 0 || !stat(job.part)?.size) throw Error('Couldn’t download this source.');
        const name = downloadName(job, fields[1], ticket.url);
        const dot = name.lastIndexOf('.');
        const stem = name.slice(0, dot);
        const ext = name.slice(dot);
        const downloads = home + '/Downloads';
        directory(downloads);
        let saved = false;
        for (let index = 1; index <= 10000; index++) {
            const final = stem + (index === 1 ? '' : ' (' + index + ')') + ext;
            const destination = downloads + '/' + final;
            if (exists(destination)) continue;
            if (files.moveItemAtPathToPathError(job.part, destination, null)) {
                result = 'Saved ' + final + ' to Downloads.';
                saved = true;
                break;
            }
            if (!exists(destination)) break;
        }
        if (!saved) throw Error('Could not save the file to Downloads.');
    } catch (error) {
        result = error.message || 'Couldn’t download this source.';
    } finally {
        for (const file of [job.part, job.headers, job.cancel]) erase(file);
        write(path, JSON.stringify({...job, result}));
    }
    return {};
}

function transferRows(session, previous) {
    const tracked = jobs();
    const active = Object.fromEntries(tracked.filter(job => !job.result).map(job => [job.sourceKey, job]));
    const rows = state(session, 'sources', []);
    const visible = rows.filter(row => active[row.sourceKey]);
    const revision = visible.map(row => [row.sourceUID, stat(active[row.sourceKey].part)?.size || 0].join(':')).join('|');
    if (revision && revision === previous) return {};
    const affected = new Set([...visible.map(row => row.sourceUID), ...(previous || '').split('|').filter(Boolean)
        .map(part => part.split(':')[0])]);
    const accent = state(session, 'source-accent', selected);
    const changes = rows.filter(row => affected.has(row.sourceUID)).map(row => {
        const updated = nativeRow(row, active[row.sourceKey], accent);
        updated['streamDownloadFill.image'] ||= null;
        updated['streamDownloadState.text'] ||= '';
        updated['streamDownloadTrack.opacity'] ||= 0;
        if (!updated['streamDownloadButton.image']) {
            updated['streamDownloadButton.image'] = {...fileImage('source-download.svg'), size: {width: 20, height: 20}};
            updated['streamDownloadButton.tooltip'] = 'Download to Downloads';
            updated['streamDownloadButton.accessibility'] = {label: 'Download to Downloads'};
        }
        return [row.sourceUID, updated];
    });
    const fields = changes.length ? {streams: {
        data: {type: 'basic', modify: {replace: {autoselect: false, srcmap: Object.fromEntries(changes)}}}}} : {};
    const output = viewUpdate(fields, {downloadRevision: revision}, false);
    if (!revision) output.pulse = {interval: 0};
    return output;
}
