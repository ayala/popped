function getStreams(id, mediaType, season, episode) {
    if (!id) return Promise.resolve([]);

    const detail = mediaType === 'tv' ? `Season ${season}, episode ${episode}` : 'Movie';
    return Promise.resolve([{
        name: 'Nuvio Sample',
        title: `${detail} · Public-domain MDN flower clip`,
        url: 'https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4'
    }]);
}

module.exports = {getStreams};
