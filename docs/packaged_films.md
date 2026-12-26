# Packaged films

Films in a container that iOS does not read (Matroska, Flash, AVI, transport streams), or with sound that it does not play
in MP4 (MP3, Opus, Vorbis, DTS), still have H.264 or HEVC pictures in most cases. `PackagedFilm` copies those pictures into
MP4 fragments while the film loads, and AVPlayer plays them from the server in the app.

```
RangeStore -> PackagerSource -> C session (FFmpeg) -> PackagerSession -> PackagedFilm -> MediaServer -> AVPlayer
```

`scripts/packager/include/Packager.h` describes the C side, `scripts/packager/README.md` how it is built and fuzzed. Without
the library (`PackagerLibrary.isIncluded` is false) `PackagedFilm` does not exist.

## Errors

| What `open()` throws | What it means |
| --- | --- |
| `PackagerError.notThisWay` | It was read properly, but the pictures or the sound must be converted, or no reader knows it |
| `PackagerError.broken` | A known container whose contents make no sense, for example MP4 without its index |
| `PackagerError.noMemory` | Nothing is known against the film |
| `RangeStoreError` | The bytes cannot be had. Nothing is known against the film |
| `CancellationError` | The task was cancelled, or the film was closed |

A film whose only sound cannot be used is refused. It never plays silently.

**Sound that begins late.** A transport stream only announces its sound at the beginning, sometimes as "private data", and what it
is like stands in its packets. Matroska says what it is like, but the header of the fragments still needs a packet for AC-3. When
there is none in the first seconds, `late.c` looks at the end, the middle and up to four other places of the film. Finds it packets
that nobody can make sense of, the film is refused. Finds it none, the film plays, `Description.lacksSound` is true, and
the log says `sound_missing`. The part before the sound is filled with silence.

## How AVPlayer wants its pieces

Measured on macOS 27.2 and in the simulator. Each of these cost a wrong picture or many seconds.

- **`#EXT-X-INDEPENDENT-SEGMENTS`** must be in the list. Without it a jump loads from about 15 seconds earlier.
- **The first picture of the first piece after a jump is taken for the beginning of that piece.** When a piece begins between
  two keyframes, the pictures from the keyframe on are needed. With their own times all later jumps miss by the difference.
  So the C code puts them into the last ticks before the piece (`squeeze` in `pieces.c`). Only a piece that does not follow
  the one before (`alone`) gets them.
- **`#EXT-X-START`** lets the player begin at the start position. Without it, it first loads the beginning of the film.
- **A piece needs sound and pictures**, if the film has both. The player waits 15 seconds, skips to where both are, or ends
  the film. So `fill.c` adds silence, and pictures that stay.
- **Pieces of unknown length** are accepted, in chunks or until the connection closes.
- **An empty piece** is passed over. With a 404 for the last pieces the film ends with an error instead.
- **Behind the real end** of a film that states a wrong length, pieces are empty and the film ends normally. After a jump to
  there the player would wait for ever, so it gets one second of the last picture and then ends. When it already had the
  empty piece, it does not ask again: **send every jump through `PackagedFilm.reachable`**.
- **The player ends with the last time of decoding**, which is before the last pictures. The last one lasts longer for that.

## Finding a place

| `places` | When | How |
| --- | --- | --- |
| `index` | The container lists its keyframes | Pieces begin at keyframes |
| `reader` | It does not, and FFmpeg can go to a time | |
| `search` | Transport and program streams, Flash, Matroska without an index | Go to a byte, look at the time there, correct |
| `share` | The times in the film cannot be trusted, for example two recordings in one file | The share of the bytes is the share of the time |

## Ahead of the player

Once a player has asked for a piece, the film makes what follows for 8 seconds (`keep(ahead:)`, more at double speed), and then
its first two pieces, with the lowest priority: the way back to the beginning is a search in some containers. Those two and the
two at the start position are never given up. A piece that the player asks for goes before all of this.
