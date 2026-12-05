# macOS

This is an unofficial community port maintained in the `a23bc/pano-scrobbler-macos`
fork. macOS is not an officially supported upstream platform; compatibility is
still being tested and some features may be incomplete or behave unexpectedly.
Packages from this fork are not Developer ID signed or notarized.

The macOS port reuses the Compose desktop app and implements its JNI contract
with AppKit, WebKit, UserNotifications, IOKit, and JavaScript for Automation.
It does not depend on the Windows/Linux native-components repository.

## Build and run

Requirements: macOS 14 or later, Xcode Command Line Tools, and JDK 25.
The default target matches the host: Apple Silicon builds arm64, Intel builds x64.
Gradle can download the JDK toolchain if one is not installed.

1. Install the compiler tools with xcode-select --install if needed.
2. Configure local.properties at the repository root as described in
   [the build instructions](../../instructions.md). Last.fm requires a valid
   lastfm.key and lastfm.secret. Set spotify.refreshToken= if the optional
   Spotify Web API integration is not used; Spotify playback detection does
   not require this token. Do not commit this file.
   Libre.fm needs its own 32-character API key from https://libre.fm/api-keys.php:
   set librefm.key and, if issued separately, librefm.secret. An empty secret
   uses the key as the secret, matching GNU FM's existing signing convention.
   These settings are optional when using only Last.fm. Missing Libre.fm
   credentials produce a sign-in error instead of sending the obsolete key.
3. From the repository root, run:

~~~sh
./gradlew :desktopApp:run
~~~

To create an application bundle and a disk image:

~~~sh
./gradlew :desktopApp:packageMacos
~~~

The app is in desktopApp/build/compose/binaries/main/app/Pano Scrobbler.app.
The disk image is dist/pano-scrobbler-macos-arm64.dmg or
dist/pano-scrobbler-macos-x64.dmg. Drag the app into Applications before using
it. The package contains its own Java runtime; end users do not need Java.
The existing desktopApp:packageNativeImage entry point also packages the DMG
on macOS; macOS uses jpackage rather than GraalVM native-image.
The Intel build supplies the missing SQLite JNI binary from AndroidX 2.6.2,
whose JNI contract matches the current driver. Java classes and Apple Silicon
continue to use the project's configured SQLite version. The macOS database
test checks native loading, disk persistence, Unicode, and binary values.

### Cross-package ARM64 on an Intel Mac

Download a macOS ARM64 JDK 25 and, optionally, the matching JRE 25 from a
trusted Java distribution. Verify their published SHA-256 checksums before
extracting them. The host still uses its Intel JDK to compile JVM bytecode
and run the packaging tools; the ARM Java executables are never run on Intel.

~~~sh
./gradlew :desktopApp:packageMacos \
  -Pmacos.targetArch=arm64 \
  -Pmacos.targetJdk=/path/to/arm64-jdk/Contents/Home \
  -Pmacos.targetRuntime=/path/to/arm64-jre/Contents/Home
~~~

If targetRuntime is omitted, the target JDK is bundled instead. Cross builds
use each module's build/cross-macos-arm64 directory, leaving host outputs
separate. The final app is under desktopApp/build/cross-macos-arm64/cross-package;
the DMG and its .sha256 file are in dist.

The cross packager replaces jpackage's host launcher with the target JDK's
launcher, bundles the target runtime, extracts ARM64 Skiko, checks the
application's architecture constant, and signs the SQLite JNI resource. It
checks every standalone Mach-O file and applies a local ad-hoc signature to
the app before creating and verifying the DMG. This is a local test package,
not a Developer ID signed or notarized release. Startup, playback permissions,
and end-to-end login still need to be tested on an Apple Silicon Mac.

Application data lives in ~/Library/Application Support/pano-scrobbler.
The existing --data-dir, --minimized, and automation arguments are supported.
For example:

~~~sh
"/Applications/Pano Scrobbler.app/Contents/MacOS/Pano Scrobbler" --minimized
~~~

## Playback and system integration

- Music.app and Spotify are discovered only while already running. Open the
  player, then select it in Pano's app list. Pano asks to read playback only
  for players you have enabled. Titles, artists, albums, duration, position,
  pause/resume, seeking, next track, and per-player mute are supported.
- Accept macOS's Automation prompt. If access is denied, enable it under
  System Settings > Privacy & Security > Automation, then toggle the player
  off and on in Pano or wait for the next retry. A denied or unavailable
  player pauses tracking rather than continuing the listening timer.
- The menu bar stays available when the window is closed. Clicking the Dock
  icon reopens the window. Cmd-Q and the menu's Quit action exit the app.
- System notifications work in the packaged app; enable them in macOS
  Notification settings if necessary. Development runs from Gradle do not
  request notification permission.
- Last.fm and Libre.fm sign-in open the default system browser. Pano obtains
  a temporary token and waits up to five minutes for approval, without a
  callback URL. Retry starts a fresh authorization request. Browser sign-in
  does not provide Last.fm website cookies for editing or deleting scrobbles.
  The native WebKit window remains available for flows requiring web cookies.
  HTTP/SOCKS proxies are supported for API requests and the WebKit window;
  the system browser uses its own network settings.
- Discord Rich Presence uses Discord's local Unix socket. Discord must be
  running on this Mac. The standard desktop Discord client is supported.
- Updates download the matching DMG and verify its GitHub asset SHA-256
  digest. Pano opens it in Finder so the user can quit and replace the app.
- To launch at login, add the installed app in System Settings > General >
  Login Items. There is no in-app login-item switch yet.

Other players, browser media sessions, media ratings, window blur, and
interactive notification buttons are not implemented on macOS. No private
MediaRemote API or Accessibility/Screen Recording permission is used.

## Tests without accounts

The native tests require only the compiler tools and JDK 21 or later:

~~~sh
desktopApp/macos/test-native.sh
~~~

They compile the real JNI library with warnings treated as errors and run it
with JNI checking enabled. They cover cross-process commands, Unicode,
isolation between data directories, Discord handshake/ping/activity/clear
with a mock server, event-loop shutdown, and deterministic Music/Spotify
metadata conversion using JXA mocks. They do not launch or control your
players, request Automation permission, or submit scrobbles. Full login and
playback tests require your own credentials and explicit macOS permission.

With local.properties configured, run the database integration test with:

~~~sh
./gradlew :composeApp:jvmTest --tests com.arn.scrobble.MacosSqliteTest
~~~

## Signing and release builds

Local builds are unsigned. To sign with an installed Developer ID identity:

~~~sh
MACOS_SIGNING_IDENTITY="Developer ID Application: Your Organization (TEAMID)" \
  ./gradlew :desktopApp:packageMacos -Pmacos.sign=true
~~~

The supplied entitlements allow the JVM's JIT and Apple Events. Notarization
is a separate release step and requires the maintainer's Apple credentials.
An unsigned local build is not a notarized public release.

The release workflow builds and tests macOS arm64 and x64 separately and
uploads each DMG alongside the other desktop artifacts. These are unofficial
community builds, not upstream-supported macOS releases. Signing is opt-in and
no signing credentials are stored in this repository; the published packages
are not Developer ID signed or notarized.
