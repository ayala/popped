ObjC.import('Foundation');
ObjC.import('AppKit');
ObjC.bindFunction('CC_SHA256', ['void*', ['void*', 'unsigned int', 'void*']]);

const unwrap = ObjC.unwrap;
const nil = value => unwrap(value) == null;
const files = $.NSFileManager.defaultManager;
const environment = ObjC.deepUnwrap($.NSProcessInfo.processInfo.environment);
const utf8 = $.NSUTF8StringEncoding;
const home = unwrap($.NSHomeDirectory());
const dataRoot = environment.alfred_workflow_data || home + '/Library/Application Support/Alfred/Workflow Data/local.alfred.popped';
const cacheRoot = (environment.alfred_workflow_cache ||
    home + '/Library/Caches/com.runningwithcrayons.Alfred/Workflow Data/local.alfred.popped') + '/popped';
const lightAppearance = unwrap($.NSUserDefaults.standardUserDefaults.stringForKey('AppleInterfaceStyle')) !== 'Dark';
function contrastIcon(name) {
    return name + (lightAppearance ? '-dark.svg' : '.svg');
}
const settings = {
    manifest: (environment.addon_manifest || '').trim(),
    tmdb: (environment.tmdb_read_token || '').trim(),
    player: (environment.media_player || '').trim() || 'IINA',
    alternate: (environment.alternate_player === undefined ? 'VLC' : environment.alternate_player).trim(),
    sound: environment.selection_sound === 'on',
    start: environment.default_media_type === 'series' ? 'series' : 'movie',
    kernelIcon: environment.search_icon === 'kernel',
};

let assets;

function unique() {
    return unwrap($.NSUUID.UUID.UUIDString);
}

function directory(path) {
    return files.createDirectoryAtPathWithIntermediateDirectoriesAttributesError(
        path, true, $({NSFilePosixPermissions: 0o700}), null
    );
}

function exists(path) {
    return files.fileExistsAtPath(path);
}

function erase(path) {
    files.removeItemAtPathError(path, null);
}

function read(path) {
    const contents = $.NSString.stringWithContentsOfFileEncodingError(path, utf8, null);
    return nil(contents) ? null : unwrap(contents);
}

function bytes(text) {
    return $(text).dataUsingEncoding(utf8);
}

function write(path, text) {
    directory(path.slice(0, path.lastIndexOf('/')));
    return bytes(text).writeToFileAtomically(path, true);
}

function parse(text, fallback = null) {
    try { return JSON.parse(text) ?? fallback; }
    catch (_) { return fallback; }
}

function stat(path) {
    if (!exists(path)) return null;
    const attributes = files.attributesOfItemAtPathError(path, null);
    if (nil(attributes)) return null;
    const size = unwrap(attributes.objectForKey($.NSFileSize));
    const time = attributes.objectForKey($.NSFileModificationDate).timeIntervalSince1970;
    return {size, time};
}

function fromCache(path, maxAge) {
    const info = stat(path);
    return info && Date.now() / 1000 - info.time < maxAge ? read(path) : null;
}

function startTask(tool, args, {capture = false, input = null, output = null} = {}) {
    const task = $.NSTask.alloc.init;
    task.executableURL = $.NSURL.fileURLWithPath(tool);
    task.arguments = args;
    task.standardError = $.NSFileHandle.fileHandleWithNullDevice;
    const pipe = capture ? $.NSPipe.pipe : null;
    task.standardOutput = pipe || output || $.NSFileHandle.fileHandleWithNullDevice;
    const feed = input === null ? null : $.NSPipe.pipe;
    task.standardInput = feed || $.NSFileHandle.fileHandleWithNullDevice;
    if (!task.launchAndReturnError(null)) throw Error('Popped could not start a macOS tool.');
    if (feed) {
        feed.fileHandleForWriting.writeData(bytes(input));
        feed.fileHandleForWriting.closeFile;
    }
    return {task, pipe};
}

function finishTask(job) {
    const output = job.pipe ? job.pipe.fileHandleForReading.readDataToEndOfFile : null;
    job.task.waitUntilExit;
    return {status: job.task.terminationStatus, output};
}

function process(tool, args, options) {
    return finishTask(startTask(tool, args, options));
}

function text(data) {
    const string = $.NSString.alloc.initWithDataEncoding(data, utf8);
    if (nil(string)) throw Error('The provider returned an unreadable response.');
    return unwrap(string);
}

function webURL(input) {
    if (typeof input !== 'string' || /[\r\n\x00]/.test(input)) return null;
    const components = $.NSURLComponents.componentsWithString(input);
    if (nil(components)) return null;
    const scheme = unwrap(components.scheme);
    const host = unwrap(components.host);
    const allowed = (scheme === 'http' || scheme === 'https') && host &&
        nil(components.user) && nil(components.password);
    return allowed && !nil(components.URL) ? components : null;
}

function href(value) {
    return unwrap(value.URL.absoluteString);
}

function curlQuote(value) {
    if (/[\r\n\x00]/.test(value)) throw Error('Invalid provider request.');
    return '"' + value.replace(/[\\"]/g, '\\$&') + '"';
}

function curlStart(url, {headers = [], timeout = 7, limit = 8_000_000, output = null,
                           headerFile = null, allowRedirects = true} = {}) {
    if (!webURL(url)) throw Error('Invalid provider URL.');
    const args = ['-q', '--config', '-', '--silent', '--fail', '--globoff', '--proto', '=http,https',
        '--proto-redir', '=http,https', '--connect-timeout', '3', '--max-time', String(timeout)];
    if (allowRedirects) args.push('--location', '--max-redirs', '3');
    if (limit) args.push('--max-filesize', String(limit));
    if (output) args.push('--output', output);
    if (headerFile) args.push('--dump-header', headerFile);
    const input = ['url = ' + curlQuote(url), ...headers.map(header => 'header = ' + curlQuote(header))].join('\n') + '\n';
    return startTask('/usr/bin/curl', args, {capture: !output, input});
}

function getJSON(url, opts = {}) {
    const result = finishTask(curlStart(url, {allowRedirects: !opts.headers, ...opts}));
    if (result.status !== 0) throw Error('The provider could not be reached.');
    const response = parse(text(result.output));
    if (!response || typeof response !== 'object') throw Error('The provider returned an unexpected response.');
    return response;
}

function cachedJSON(key, age, load) {
    const path = cacheRoot + '/' + key + '.json';
    const cached = parse(fromCache(path, age));
    if (cached !== null) return cached;
    const result = load();
    write(path, JSON.stringify(result));
    return result;
}

function keyFor(value) {
    const data = bytes(value);
    const digest = $.NSMutableData.dataWithLength(32);
    $.CC_SHA256(data.bytes, data.length, digest.mutableBytes);
    return unwrap(digest.base64EncodedStringWithOptions(0)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function cachedImagePath(url) {
    if (!url) return null;
    const destination = cacheRoot + '/stock-art-' + keyFor(url) + '.img';
    const cached = stat(destination);
    return cached && cached.size && Date.now() / 1000 - cached.time < 86400 ? destination : null;
}

function cachedImages(urls) {
    directory(cacheRoot);
    const entries = Array.from(new Set(urls.filter(Boolean)), url => {
        const destination = cacheRoot + '/stock-art-' + keyFor(url) + '.img';
        return {url, destination, path: cachedImagePath(url)};
    });
    for (let offset = 0; offset < entries.length; offset += 6) {
        const batch = entries.slice(offset, offset + 6).filter(item => !item.path);
        for (const item of batch) {
            try {
                item.temporary = cacheRoot + '/stock-image-' + unique();
                item.job = curlStart(item.url, {timeout: 3, output: item.temporary});
            } catch (_) {}
        }
        for (const item of batch) {
            if (!item.job) continue;
            const ok = finishTask(item.job).status === 0;
            if (ok && !nil($.NSImage.alloc.initWithContentsOfFile(item.temporary))) {
                if (!exists(item.destination)) files.moveItemAtPathToPathError(item.temporary, item.destination, null);
                else if (exists(item.temporary)) files.replaceItemAtURLWithItemAtURLBackupItemNameOptionsResultingItemURLError(
                    $.NSURL.fileURLWithPath(item.destination), $.NSURL.fileURLWithPath(item.temporary), null, 0, null, null);
            }
            erase(item.temporary);
            item.path = exists(item.destination) ? item.destination : null;
        }
    }
    return Object.fromEntries(entries.map(item => [item.url, item.path]));
}

function localAction(url, player) {
    if (!webURL(url)) throw Error('This link can’t be opened.');
    const args = player ? ['-a', player, url] : [url];
    if (process('/usr/bin/open', args).status !== 0) throw Error('Could not open the configured player.');
}

function copyURL(url) {
    const board = $.NSPasteboard.generalPasteboard;
    board.clearContents;
    if (!board.setStringForType(url, $.NSPasteboardTypeString)) throw Error('Could not copy the stream link.');
}

function playTick(episode) {
    if (settings.sound) process('/usr/bin/afplay', [assets + '/' + (episode ? 'episode-selection-tick.wav' : 'selection-tick.wav')]);
}
