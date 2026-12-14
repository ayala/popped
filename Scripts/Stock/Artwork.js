ObjC.import('CoreImage');
ObjC.import('CoreGraphics');
ObjC.import('ImageIO');

let imageContext;

function context() {
    if (!imageContext) imageContext = $.CIContext.contextWithOptions($({}));
    return imageContext;
}

function filter(name, inputs) {
    const effect = $.CIFilter.filterWithName(name);
    for (const [key, value] of Object.entries(inputs)) effect.setValueForKey(value, key);
    return effect.outputImage;
}

function ramp(from, to, first, last, width, height) {
    return filter('CISmoothLinearGradient', {
        inputPoint0: $.CIVector.vectorWithXY(0, from), inputPoint1: $.CIVector.vectorWithXY(0, to),
        inputColor0: $.CIColor.colorWithRedGreenBlueAlpha(...first),
        inputColor1: $.CIColor.colorWithRedGreenBlueAlpha(...last),
    }).imageByCroppingToRect($.NSMakeRect(0, 0, width, height));
}

function sizedPortrait(source, width, height) {
    const image = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(source));
    if (nil(image) || image.extent.size.width <= 0 || image.extent.size.height <= 0) return null;
    const size = image.extent.size;
    const scale = Math.max(width / size.width, height / size.height);
    const scaled = image.imageByApplyingTransform($.CGAffineTransformMakeScale(scale, scale));
    const frame = scaled.extent;
    return scaled.imageByApplyingTransform($.CGAffineTransformMakeTranslation(
        (width - frame.size.width) / 2 - frame.origin.x, (height - frame.size.height) / 2 - frame.origin.y
    )).imageByCroppingToRect($.NSMakeRect(0, 0, width, height));
}

function colorSample(image) {
    const average = filter('CIAreaAverage', {inputImage: image, inputExtent: $.CIVector.vectorWithCGRect(image.extent)});
    const pixel = context().createCGImageFromRect(average, $.NSMakeRect(0, 0, 1, 1));
    const color = $.NSBitmapImageRep.alloc.initWithCGImage(pixel).colorAtXY(0, 0).colorUsingColorSpace($.NSColorSpace.sRGBColorSpace);
    const channel = component => Math.round(255 * Math.max(0, Math.min(1, component))).toString(16).padStart(2, '0');
    return '#' + [color.redComponent, color.greenComponent, color.blueComponent].map(channel).join('').toUpperCase();
}

function png(image, path) {
    const data = context().PNGRepresentationOfImageFormatColorSpaceOptions(
        image, $.kCIFormatRGBA8, $.CGColorSpaceCreateDeviceRGB(), $({})
    );
    return !nil(data) && data.writeToFileAtomically(path, true);
}

function composePortrait(source) {
    if (!source) return null;
    const base = 'stock-details-v1-' + keyFor(source);
    return cachedJSON(base, 86400, () => {
        const width = 800;
        const height = 1200;
        const image = sizedPortrait(source, width, height);
        if (!image) return {path: source, color: '#1B2224'};
        const full = $.NSMakeRect(0, 0, width, height);
        const blurMask = ramp(0, height * .43, [1, 1, 1, 1], [0, 0, 0, 1], width, height);
        const blurred = filter('CIMaskedVariableBlur', {
            inputImage: image.imageByClampingToExtent, inputMask: blurMask, inputRadius: 54,
        }).imageByCroppingToRect(full);
        const shadow = ramp(0, height * .65, [0, 0, 0, .4], [0, 0, 0, 0], width, height);
        const shaded = filter('CISourceAtopCompositing', {inputImage: shadow, inputBackgroundImage: blurred});
        const mask = ramp(0, height * .55, [1, 1, 1, 0], [1, 1, 1, .98], width, height);
        const transparent = $.CIImage.imageWithColor($.CIColor.colorWithRedGreenBlueAlpha(0, 0, 0, 0)).imageByCroppingToRect(full);
        const result = filter('CIBlendWithAlphaMask', {
            inputImage: shaded, inputBackgroundImage: transparent, inputMaskImage: mask,
        }).imageByCroppingToRect(full);
        const path = cacheRoot + '/' + base + '.png';
        return {path: png(result, path) ? path : source, color: colorSample(image)};
    });
}

function downloadFill(percent) {
    const width = 4096;
    const height = 2;
    const path = cacheRoot + '/stock-progress-opaque-' + percent + '.png';
    if (exists(path)) return path;
    const extent = $.NSMakeRect(0, 0, width, height);
    const blank = $.CIImage.imageWithColor($.CIColor.colorWithRedGreenBlueAlpha(0, 0, 0, 0)).imageByCroppingToRect(extent);
    const color = $.CIImage.imageWithColor($.CIColor.colorWithRedGreenBlue(43 / 255, 241 / 255, 112 / 255));
    const fill = color.imageByCroppingToRect($.NSMakeRect(0, 0, Math.round(width * percent / 100), height));
    const output = filter('CISourceOverCompositing', {inputImage: fill, inputBackgroundImage: blank});
    return png(output.imageByCroppingToRect(extent), path) ? path : null;
}

function setPNGAnimationTiming(path, frames, frameDuration) {
    const file = $.NSFileHandle.fileHandleForUpdatingAtPath(path);
    if (nil(file)) return false;
    let frame = 0;
    try {
        file.seekToFileOffset(8);
        while (frame < frames) {
            const offset = file.offsetInFile;
            const header = file.readDataOfLength(8);
            if (Number(header.length) !== 8) return false;
            const bytes = dataBytes(header);
            const size = bytes.slice(0, 4).reduce((value, byte) => value * 256 + byte, 0);
            const type = String.fromCharCode(...bytes.slice(4));
            if (type === 'acTL' || type === 'fcTL') {
                const chunk = bytes.slice(4).concat(dataBytes(file.readDataOfLength(size)));
                if (type === 'acTL') chunk[11] = 1; // Play once.
                else {
                    chunk.splice(24, 4, 0, frameDuration, 3, 232);
                    frame++;
                }
                let crc = -1;
                for (const byte of chunk) {
                    crc ^= byte;
                    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
                }
                crc = ~crc;
                chunk.push(crc >>> 24, (crc >>> 16) & 255, (crc >>> 8) & 255, crc & 255);
                file.seekToFileOffset(Number(offset) + 4);
                const rewritten = $.NSData.alloc.initWithBase64EncodedStringOptions(base64Encode(chunk), 0);
                file.writeData(rewritten);
            } else {
                file.seekToFileOffset(Number(offset) + size + 12);
            }
        }
        return true;
    } finally { file.closeFile; }
}

function dataBytes(data) {
    return base64Bytes(unwrap(data.base64EncodedStringWithOptions(0)));
}

function fadedArtwork(source, hold = 0) {
    const reduceMotion = $.NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (!source || reduceMotion) return source;
    const version = hold ? 'v5' : 'v3';
    const path = cacheRoot + '/stock-artwork-fade-' + version + '-' +
        keyFor([source, hold, reduceMotion].join('|')) + '.png';
    if (exists(path)) return path;
    const temporary = path + '-' + unique();
    try {
        const image = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(source));
        if (nil(image)) return source;
        // AppKit uses the first frame duration throughout, so two 60 ms frames give a 120 ms hold.
        const frameDuration = hold ? 60 : 50;
        const levels = [.44, .68, .86, .96, 1];
        if (hold) levels.unshift(...Array(Math.round(hold / frameDuration)).fill(0));
        const encoder = $.CGImageDestinationCreateWithURL($.NSURL.fileURLWithPath(temporary), $('public.png'), levels.length, null);
        for (const opacity of levels) {
            const painted = opacity === 1 ? image : filter('CIColorMatrix', {inputImage: image,
                inputAVector: $.CIVector.vectorWithXYZW(0, 0, 0, opacity)});
            $.CGImageDestinationAddImage(encoder, context().createCGImageFromRect(painted, image.extent), null);
        }
        if (!$.CGImageDestinationFinalize(encoder) || !setPNGAnimationTiming(temporary, levels.length, frameDuration)) return source;
        files.moveItemAtPathToPathError(temporary, path, null);
        return exists(path) ? path : source;
    } catch (_) { return source; }
    finally { if (exists(temporary)) erase(temporary); }
}

function backButtonFrost(poster, layout, series) {
    if (!poster) return null;
    const width = series ? sidebarWidth(layout) : Math.floor(layout.height / 3) * 2;
    const height = Math.floor(width * 1.5);
    const path = cacheRoot + '/stock-back-frost-' + keyFor([poster, width, height].join('|')) + '.png';
    if (exists(path)) return path;
    try {
        const scale = 2;
        // These are the Details Back button’s 42-point size and 12-point top and left insets.
        const crop = $.NSMakeRect(12 * scale, (height - 54) * scale, 42 * scale, 42 * scale);
        const image = sizedPortrait(poster, width * scale, height * scale);
        if (!image) return null;
        const blurred = filter('CIGaussianBlur', {inputImage: image.imageByClampingToExtent, inputRadius: 19 * scale})
            .imageByCroppingToRect(crop);
        return png(filter('CIExposureAdjust', {inputImage: blurred, inputEV: -.55}), path) ? path : null;
    } catch (_) { return null; }
}

function episodeStillArtwork(source, layout, zoom) {
    const {width, height} = seriesStill(layout);
    const seasonWidth = seasonWidths[zoom];
    const path = cacheRoot + '/stock-series-still-v3-' + keyFor([source, width, height, seasonWidth].join('|')) + '.png';
    if (exists(path)) return path;
    try {
        const scale = 2;
        const viewport = $.NSMakeRect(0, 0, width * scale, height * scale);
        const photo = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(source));
        if (nil(photo)) return null;
        const original = context().createCGImageFromRect(photo, photo.extent);
        const {width: iw, height: ih} = photo.extent.size;
        const fit = Math.max(viewport.size.width / iw, viewport.size.height / ih);
        const horizontal = (viewport.size.width - iw * fit) / 2;
        const vertical = (viewport.size.height - ih * fit) / 2;
        const canvas = artworkCanvas(viewport.size.width, viewport.size.height);
        $.CGContextSetInterpolationQuality(canvas, $.kCGInterpolationHigh);
        $.CGContextDrawImage(canvas, $.NSMakeRect(horizontal, vertical, iw * fit, ih * fit), original);

        const still = $.CIImage.imageWithCGImage($.CGBitmapContextCreateImage(canvas));
        const clamped = still.imageByClampingToExtent;
        const mask = filter('CIRadialGradient', {
            inputCenter: $.CIVector.vectorWithXY(0, 0),
            inputRadius0: viewport.size.width * .13, inputRadius1: viewport.size.width * .64,
            inputColor0: $.CIColor.colorWithRedGreenBlue(1, 1, 1), inputColor1: $.CIColor.colorWithRedGreenBlue(0, 0, 0),
        }).imageByApplyingTransform($.CGAffineTransformMakeScale(1, height / width * 1.72));
        const softer = filter('CIGaussianBlur', {inputImage: clamped, inputRadius: 19 * scale}).imageByCroppingToRect(viewport);
        const softened = filter('CIBlendWithMask', {inputImage: softer, inputBackgroundImage: still, inputMaskImage: mask});
        $.CGContextDrawImage(canvas, viewport, context().createCGImageFromRect(softened, viewport));

        const patch = $.NSMakeRect((width - 18 - seasonWidth) * scale, (height - 60) * scale, seasonWidth * scale, 42 * scale);
        const frosted = filter('CIGaussianBlur', {inputImage: clamped, inputRadius: 19 * scale});
        const shape = $.CGPathCreateWithRoundedRect(patch, 9 * scale, 9 * scale, null);
        $.CGContextAddPath(canvas, shape);
        $.CGContextClip(canvas);
        $.CGContextDrawImage(canvas, patch, context().createCGImageFromRect(frosted, patch));
        $.CGContextSetRGBFillColor(canvas, .43, .42, .40, .36);
        $.CGContextFillRect(canvas, patch);
        return saveArtworkCanvas(canvas, path);
    } catch (_) { return null; }
}

function artworkCanvas(width, height) {
    return $.CGBitmapContextCreate(null, width, height, 8, 0, $.CGColorSpaceCreateWithName($.kCGColorSpaceSRGB), 1);
}

function saveArtworkCanvas(canvas, path) {
    directory(cacheRoot);
    const bitmap = $.NSBitmapImageRep.alloc.initWithCGImage($.CGBitmapContextCreateImage(canvas));
    const data = bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
    return !nil(data) && data.writeToFileAtomically(path, true) ? path : null;
}

function seriesIdentityWash(color) {
    const rgb = parseInt(color.slice(1, 7), 16);
    const path = cacheRoot + '/stock-series-wash-v1-' + rgb + '.png';
    if (exists(path)) return path;
    const size = 256;
    const channels = [rgb >> 16, (rgb >> 8) & 255, rgb & 255].map(channel => channel * .32);
    const stops = [[0, .78], [.28, .54], [.70, .12], [1, 0]];
    const pixels = new Uint8Array(size * size * 4);
    for (let y = 0; y < size; y++) {
        for (let x = 0; x < size; x++) {
            const radius = Math.hypot((x + .5) / size, (size - y - .5) / (size * 1.5)) / .64;
            const stop = stops.findIndex(([position]) => position > radius);
            if (stop < 1) continue;
            const [start, first] = stops[stop - 1];
            const [end, last] = stops[stop];
            const alpha = first + (radius - start) / (end - start) * (last - first);
            const offset = (y * size + x) * 4;
            pixels[offset] = Math.round(channels[0] * alpha);
            pixels[offset + 1] = Math.round(channels[1] * alpha);
            pixels[offset + 2] = Math.round(channels[2] * alpha);
            pixels[offset + 3] = Math.round(alpha * 255);
        }
    }
    const bytes = $.NSData.alloc.initWithBase64EncodedStringOptions(base64Encode(pixels), 0);
    const image = $.CIImage.imageWithBitmapDataBytesPerRowSizeFormatColorSpace(bytes, size * 4,
        $.NSMakeSize(size, size), $.kCIFormatRGBA8, $.CGColorSpaceCreateDeviceRGB());
    directory(cacheRoot);
    return png(image, path) ? path : null;
}

function episodeFrost(poster) {
    if (!poster) return null;
    const path = cacheRoot + '/stock-rail-frost-' + keyFor(poster) + '.png';
    if (exists(path)) return path;
    const image = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(poster));
    if (nil(image)) return null;
    const blur = filter('CIGaussianBlur', {inputImage: image.imageByClampingToExtent, inputRadius: 28});
    return png(blur.imageByCroppingToRect(image.extent), path) ? path : null;
}

function whiteLogoPixels(rgba, width, height) {
    const histogram = new Uint32Array(256);
    const luminance = (index, alpha) => Math.min(255, Math.floor(
        (54 * rgba[index] + 183 * rgba[index + 1] + 19 * rgba[index + 2]) * 255 / (256 * alpha)));
    let count = 0;
    for (let index = 0; index < rgba.length; index += 4) {
        const alpha = rgba[index + 3];
        if (alpha < 192) continue;
        histogram[luminance(index, alpha)]++;
        count++;
    }
    const percentile = target => {
        let total = 0;
        for (let level = 0; level < histogram.length; level++) {
            total += histogram[level];
            if (total > target) return level;
        }
        return 255;
    };
    const low = percentile(Math.floor(count / 100)), high = percentile(Math.floor(count * 99 / 100));
    // Keep the original silhouette and express interior contrast through opacity.
    for (let index = 0; index < rgba.length; index += 4) {
        const alpha = rgba[index + 3];
        if (!alpha) continue;
        const tone = high - low < 36 ? 1 : Math.min(1, Math.max(0, (luminance(index, alpha) - low) / (high - low)));
        const value = Math.round(alpha * (.2 + .8 * tone));
        rgba[index] = rgba[index + 1] = rgba[index + 2] = rgba[index + 3] = value;
    }
    const data = $.NSData.alloc.initWithBase64EncodedStringOptions(base64Encode(rgba), 0);
    return $.CIImage.imageWithBitmapDataBytesPerRowSizeFormatColorSpace(data, width * 4,
        $.NSMakeSize(width, height), $.kCIFormatRGBA8, $.CGColorSpaceCreateDeviceRGB());
}

function normalizeLogo(source, monochrome) {
    if (!source) return null;
    const key = 'stock-' + (monochrome ? 'white' : 'color') + '-logo-v3-' + keyFor(source);
    const destination = cacheRoot + '/' + key + '.png';
    const record = parse(fromCache(cacheRoot + '/' + key + '.json', 86400));
    if (record && exists(destination)) return record;
    try {
        const original = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(source));
        if (nil(original)) return null;
        const extent = original.extent;
        const scale = Math.min(1, 780 / Math.max(extent.size.width, extent.size.height));
        const image = original.imageByApplyingTransform($.CGAffineTransformMakeScale(scale, scale));
        const width = Math.floor(image.extent.size.width);
        const height = Math.floor(image.extent.size.height);
        if (width < 1 || height < 1) return null;
        const origin = image.extent.origin;
        const frame = $.NSMakeRect(origin.x, origin.y, width, height);
        const pixels = $.NSMutableData.dataWithLength(width * height * 4);
        context().renderToBitmapRowBytesBoundsFormatColorSpace(image, pixels.mutableBytes, width * 4,
            frame, $.kCIFormatRGBA8, $.CGColorSpaceCreateDeviceRGB());
        const rgba = base64Bytes(unwrap(pixels.base64EncodedStringWithOptions(0)));
        const output = monochrome ? whiteLogoPixels(rgba, width, height) : image;
        let left = width, right = -1, bottom = height, top = -1, hasTransparency = false;
        for (let y = 0; y < height; y++) {
            for (let x = 0; x < width; x++) {
                const value = rgba[(y * width + x) * 4 + 3];
                hasTransparency ||= value < 245;
                if (value < 13) continue;
                left = Math.min(left, x); right = Math.max(right, x);
                bottom = Math.min(bottom, y); top = Math.max(top, y);
            }
        }
        if (!hasTransparency || right < left || top < bottom) return null;
        // Bitmap rows are top-down. Core Image crops from the bottom edge.
        const crop = $.NSMakeRect(output.extent.origin.x + left, output.extent.origin.y + height - top - 1,
            right - left + 1, top - bottom + 1);
        if (!png(output.imageByCroppingToRect(crop), destination)) return null;
        const result = {path: destination, aspect: crop.size.width / crop.size.height};
        write(cacheRoot + '/' + key + '.json', JSON.stringify(result));
        return result;
    } catch (_) { return null; }
}

function menuFrost(cards, layout, category) {
    const x = category ? layout.width - 210 : 5;
    const y = category ? 47 : 86;
    const height = category ? 142 : 232;
    const width = 210;
    const pad = 32;
    const sample = $.NSMakeRect(0, 0, width + 2 * pad, height + 2 * pad);
    const column = (layout.width - 35) / 6;
    const art = cards.slice(0, 12).flatMap((card, index) => {
        if (!card.artwork || !card.artwork.startsWith(cacheRoot + '/stock-art-')) return [];
        const left = index % 6 * (column + 7) + (column - layout.posterWidth) / 2;
        const top = 101 + Math.floor(index / 6) * (layout.cardHeight + 13);
        if (left + layout.posterWidth < x - pad || left > x + width + pad ||
            top + layout.posterHeight < y - pad || top > y + height + pad) return [];
        return [{path: card.artwork, left: left - x + pad, bottom: y + height + pad - top - layout.posterHeight}];
    });
    if (!art.length) return null;
    const output = cacheRoot + (lightAppearance ? '/stock-menu-light-' : '/stock-menu-') +
        keyFor(JSON.stringify([x, y, height, layout.posterHeight, art])) + '.png';
    if (exists(output)) return output;
    const base = lightAppearance ? [.94, .92, .90] : [.19, .19, .22];
    let image = $.CIImage.imageWithColor($.CIColor.colorWithRedGreenBlue(...base)).imageByCroppingToRect(sample);
    for (const item of art) {
        const input = sizedPortrait(item.path, layout.posterWidth, layout.posterHeight);
        if (!input) continue;
        const placed = input.imageByApplyingTransform($.CGAffineTransformMakeTranslation(item.left, item.bottom));
        image = filter('CISourceOverCompositing', {inputImage: placed, inputBackgroundImage: image});
    }
    const frame = $.NSMakeRect(pad, pad, width, height);
    const softened = filter('CIGaussianBlur', {inputImage: image.imageByCroppingToRect(sample).imageByClampingToExtent, inputRadius: 13})
        .imageByCroppingToRect(frame);
    const channels = lightAppearance ? [.94, .92, .90, .72] : [.12, .12, .15, .38];
    const tint = $.CIImage.imageWithColor($.CIColor.colorWithRedGreenBlueAlpha(...channels)).imageByCroppingToRect(frame);
    return png(filter('CISourceOverCompositing', {inputImage: tint, inputBackgroundImage: softened}), output) ? output : null;
}

function seasonFrost(still, layout, width, height) {
    if (!still || !still.startsWith(cacheRoot + '/stock-art-')) return null;
    const preview = seriesStill(layout);
    const top = 77;
    if (preview.height < height + top || preview.width < width + 18) return null;
    const path = cacheRoot + '/stock-season-frost-v4-' + keyFor(JSON.stringify([still, preview, width, height])) + '.png';
    if (exists(path)) return path;
    const image = sizedPortrait(still, preview.width, preview.height);
    if (!image) return null;
    const crop = $.NSMakeRect(preview.width - 18 - width, preview.height - top - height, width, height);
    const blur = filter('CIGaussianBlur', {inputImage: image.imageByClampingToExtent, inputRadius: 19}).imageByCroppingToRect(crop);
    const shaded = filter('CIExposureAdjust', {inputImage: blur, inputEV: -.55});
    return png(shaded, path) ? path : null;
}
