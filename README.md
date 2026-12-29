# Drawl

**The lyrics of the song you are playing in Apple Music, over everything on your Mac, set like the type in a lyric edit.**

![Large see-through words landing over a code editor in time with a song. A held word widens for as long as it is sung.](docs/demo.gif)

*That is `--demo`: lines written for this project, at 50% opacity. The default is fainter, 24%.*

To drawl is to stretch your vowels. Here the letters do it. Drawl sits in the menu bar, clicks go through the words, and
the app you are working in stays in front.

## How the type works

The voice drives it.

- A word is as large and as wide as it is long to sing. Quick words are set together as a block.
- A held word lands condensed. Its letters then open up along the width axis of the system font until the singer lets go.
- That word also takes the most vivid colour of the album cover.
- Words still to come wait in their places as outlines, so you can sing along. A held word swells until it fills its
  outline: when it is full, let go. After a break the outlines come up almost three seconds early.
- The words after those wait below them, nearly as large, and move up when it is their turn.
- A ball counts you in, as in karaoke: up to three bounces on the first word, then it lands on every word when it is
  sung and rolls along the held ones. Songs without word times get the count-in only.
- Background vocals run small, below the rest.

If you want something quieter, the Calm look shows one line at the bottom of the screen.

## Install

There is no signed download, so you build it. You need macOS 14 or later and Swift 6 (Xcode 16 or its command line tools).

```bash
git clone https://github.com/kadirbalalan/drawl.git
cd drawl
scripts/build.sh
cp -R build/Drawl.app /Applications/
open /Applications/Drawl.app
```

macOS asks once whether Drawl may control Music. It needs that to read the song and the position. Play something, and
the words come up.

So far it has only been run on one Mac, an M1 Max with macOS 27. If it fails on yours, please open an issue.

## Use

Control+Option+L hides and shows the words from any app. The speech bubble in the menu bar has the rest: look, size,
opacity, position, fading under the pointer, what comes next, the ball, timing, and opening at login.

If the words run ahead of the song or behind it, move them in steps of 0.1 s under Timing.

## Where the lyrics come from

1. **Apple Music's own cache on your Mac.** Music saves the lyrics of the songs you play there, often with a time for every
   syllable. Drawl opens that file read-only. This is not a public interface, so an update of Music can break it.
2. **[LRCLIB](https://lrclib.net)**, when the cache has nothing. Drawl sends it the title, artist, album and length of the
   song. This is the only thing the app sends anywhere.

Some songs only have a time for each line. Their lines arrive whole.

Lyrics it has found are kept in `~/Library/Application Support/Drawl/lyrics`, 500 songs at most. This repository contains
no lyrics except the lines written for the demo and the tests.

## Work on it

```bash
swift test
.build/release/Drawl --demo             # the lines above, on your screen, without Music
.build/release/Drawl --probe            # what Music is playing and where its lyrics come from
.build/release/Drawl --audit            # layout faults over every song in Music's cache; exits 1 if there are any
.build/release/Drawl --bench            # CPU, memory and frame times over three of those songs
.build/release/Drawl --filmstrip DIR    # contact sheets of the animation
scripts/demo-gif.sh                       # draws docs/demo.gif, needs ffmpeg
```

None of these print lyrics.

| File | What it does |
|---|---|
| `AppleMusicCacheReader`, `TTMLParser` | Find the song in Music's cache and read its timed lyrics |
| `PlaybackClock` | Song time between Music's slow answers |
| `BeatSplitter` | Turns a line into beats: a few words that share the screen |
| `Choreography` | Lays a song out once, then gives the scene for any moment of it |
| `LyricType` | Letter outlines, and the blend between two widths of a word |
| `LyricStage` | Core Animation layers that mirror the scene |

`Choreography.scene(at:)` is a pure function of song time, so any frame can be drawn again and looked at.

## License

[MIT](LICENSE). Not affiliated with Apple. Apple Music is a trademark of Apple Inc.
