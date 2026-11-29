// JavaScript for Automation. Arguments are passed directly to osascript, never a shell.
function run(argv) {
    var action = argv[0];
    var bundleId = argv[1];
    if (bundleId !== 'com.apple.Music' && bundleId !== 'com.spotify.client')
        throw new Error('Unsupported player');
    var app = Application(bundleId);
    if (!app.running()) return JSON.stringify({ running: false });
    if (action === 'skip') { app.nextTrack(); return '{}'; }
    if (action === 'volume') {
        var previous = app.soundVolume();
        app.soundVolume = Number(argv[2]);
        return JSON.stringify({ volume: previous });
    }
    if (action !== 'snapshot') throw new Error('Unsupported action');
    var state = app.playerState();
    if (state !== 'playing' && state !== 'paused')
        return JSON.stringify({ running: true, state: 'Stopped' });
    var track = app.currentTrack;
    function optional(getter, fallback) {
        try { return getter(); } catch (_) { return fallback; }
    }
    function text(value) { return typeof value === 'string' ? value : ''; }
    function number(value) {
        var result = Number(value);
        return isFinite(result) && result >= 0 ? result : 0;
    }
    var spotify = bundleId === 'com.spotify.client';
    return JSON.stringify({
        running: true, state: state === 'playing' ? 'Playing' : 'Paused',
        title: text(track.name()), artist: text(track.artist()), album: text(track.album()),
        albumArtist: text(optional(function () { return track.albumArtist(); }, '')),
        trackNumber: number(optional(function () { return track.trackNumber(); }, 0)),
        duration: Math.round(number(track.duration()) * (spotify ? 1 : 1000)),
        position: Math.round(number(app.playerPosition()) * 1000),
        artUrl: spotify ? text(optional(function () { return track.artworkUrl(); }, '')) : '',
        trackUrl: spotify ? text(optional(function () { return track.spotifyUrl(); }, '')) : ''
    });
}
