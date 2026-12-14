ObjC.import('ApplicationServices');

const base64Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function base64Bytes(encoded) {
    const decoded = [];
    let value = 0, bits = 0;
    for (const letter of encoded.replace(/=+$/, '')) {
        value = (value << 6) | base64Alphabet.indexOf(letter);
        bits += 6;
        if (bits >= 8) { bits -= 8; decoded.push((value >> bits) & 255); }
    }
    return decoded;
}
function base64Encode(bytes_) {
    let result = '';
    for (let index = 0; index < bytes_.length; index += 3) {
        const chunk = (bytes_[index] << 16) | ((bytes_[index + 1] || 0) << 8) | (bytes_[index + 2] || 0);
        result += base64Alphabet[chunk >> 18] + base64Alphabet[(chunk >> 12) & 63] +
            (index + 1 < bytes_.length ? base64Alphabet[(chunk >> 6) & 63] : '=') +
            (index + 2 < bytes_.length ? base64Alphabet[chunk & 63] : '=');
    }
    return result;
}
function accessibilityAttribute(element, attribute) {
    const output = Ref();
    return $.AXUIElementCopyAttributeValue(element, attribute, output) === 0 ? output[0] : null;
}
function searchBoundary(query) {
    const shortcuts = keyboard();
    return query ? ($.AXIsProcessTrusted() ? [shortcuts.searchRight].filter(Boolean) : []) :
        [shortcuts.emptySearchRight].filter(Boolean);
}
function caretAtEnd(query) {
    if (!$.AXIsProcessTrusted()) return false;
    const host = Number(environment.POPPED_ALFRED_PID);
    const applications = (host > 1 ? [$.AXUIElementCreateApplication(host)] : []).concat($.AXUIElementCreateSystemWide());
    for (const app of applications) {
        $.AXUIElementSetMessagingTimeout(app, .25);
        const field = accessibilityAttribute(app, $.kAXFocusedUIElementAttribute);
        if (!field || unwrap(accessibilityAttribute(field, $.kAXRoleAttribute)) !== 'AXTextField' ||
            unwrap(accessibilityAttribute(field, $.kAXDescriptionAttribute)) !== 'Search titles' ||
            unwrap(accessibilityAttribute(field, $.kAXValueAttribute)) !== query) continue;
        const selection = accessibilityAttribute(field, $.kAXSelectedTextRangeAttribute);
        if (!selection) return false;
        const raw = $.NSMutableData.dataWithLength(16);
        if (!$.AXValueGetValue(selection, 4, raw.mutableBytes)) return false;
        const buffer = base64Bytes(unwrap(raw.base64EncodedStringWithOptions(0)));
        const integer = offset => buffer.slice(offset, offset + 8).reduce((sum, byte, index) => sum + byte * 256 ** index, 0);
        const start = integer(0);
        const length = integer(8);
        const end = start + length;
        if (end > query.length) return false;
        if (!length && end === query.length) return true;
        const glyph = length ? null : $(query).rangeOfComposedCharacterSequenceAtIndex(end);
        const next = glyph ? glyph.location + glyph.length : end;
        const bufferData = Array.from({length: 16}, (_, index) => index < 8 ? Math.floor(next / 256 ** index) & 255 : 0);
        const data = $.NSData.alloc.initWithBase64EncodedStringOptions(base64Encode(bufferData), 0);
        const value = $.AXValueCreate(4, data.bytes);
        $.AXUIElementSetAttributeValue(field, $.kAXSelectedTextRangeAttribute, value);
        return false;
    }
    return false;
}
