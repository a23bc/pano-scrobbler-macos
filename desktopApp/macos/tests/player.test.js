// Run with osascript -l JavaScript tests/player.test.js /absolute/path/to/player.js
ObjC.import('Foundation');
function run(argv) {
    var source = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null).js;
    function check(value, message) { if (!value) throw new Error(message); }
    function read(app, action, id, value) {
        var player = Function('Application', source + '; return run;')(function () { return app; });
        return JSON.parse(player([action || 'snapshot', id || 'com.apple.Music', value]));
    }
    check(read({running: function () { return false; }}).running === false, 'closed player');
    var app = {
        running: function () { return true; }, playerState: function () { return 'playing'; },
        playerPosition: function () { return 12.75; },
        currentTrack: {
            name: function () { return '音乐 🎵\nTitle'; }, artist: function () { return 'A, B'; },
            album: function () { return 'Album'; }, duration: function () { return 180.5; }
        }
    };
    var music = read(app);
    check(music.title === '音乐 🎵\nTitle' && music.artist === 'A, B', 'Unicode metadata');
    check(music.duration === 180500 && music.position === 12750, 'Music milliseconds');
    check(music.albumArtist === '' && music.trackNumber === 0, 'optional fields');
    app.currentTrack.duration = function () { return 180500; };
    app.currentTrack.artworkUrl = function () { return 'https://example.com/art'; };
    var spotify = read(app, 'snapshot', 'com.spotify.client');
    check(spotify.duration === 180500 && spotify.artUrl === 'https://example.com/art', 'Spotify milliseconds/artwork');
    app.playerState = function () { return 'paused'; };
    check(read(app).state === 'Paused', 'pause');
    app.currentTrack.name = function () { return null; };
    app.currentTrack.duration = function () { return NaN; };
    app.playerPosition = function () { return undefined; };
    var missing = read(app);
    check(missing.title === '' && missing.duration === 0 && missing.position === 0, 'missing fields are safe');
    app.playerState = function () { return 'stopped'; };
    app.currentTrack = null;
    check(read(app).state === 'Stopped', 'stopped without current track');
    var skipped = false; app.nextTrack = function () { skipped = true; };
    read(app, 'skip'); check(skipped, 'skip');
    app.soundVolume = function () { return 73; };
    check(read(app, 'volume', 'com.apple.Music', '0').volume === 73 && app.soundVolume === 0, 'mute saves volume');
    var rejected = false;
    try { read(app, 'snapshot', 'injected.player'); } catch (_) { rejected = true; }
    check(rejected, 'player allowlist');
    return 'PASS: Music/Spotify metadata, duration units, pause/stop, Unicode, optional fields, skip/mute, allowlist';
}
