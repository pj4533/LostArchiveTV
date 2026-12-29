# Packaged films

Films in a container that iOS does not read (Matroska, Flash, AVI, transport streams), or with sound that it does not play
in MP4 (MP3, Opus, Vorbis, DTS), still have H.264 or HEVC pictures in most cases. `PackagedFilm` copies those pictures into
MP4 fragments while the film loads, and AVPlayer plays them from the server in the app.

```
RangeStore -> PackagerSource -> C session (FFmpeg) -> PackagerSession -> PackagedFilm -> MediaServer -> AVPlayer
```

`scripts/packager/include/Packager.h` describes the C side, `scripts/packager/README.md` how it is built and fuzzed. Without
the library (`PackagerLibrary.isIncluded` is false) `PackagedFilm` does not exist.

With `converts: true`, a film whose pictures iOS does not play is converted to H.264 on the way (see below). Without it such
a film is `notThisWay`.

## Errors

| What `open()` throws | What it means |
| --- | --- |
| `PackagerError.notThisWay` | It was read properly, but the pictures or the sound must be converted, or no reader knows it |
| `PackagerError.broken` | A known container whose contents make no sense, for example MP4 without its index |
| `UnindexedFilm.NoDecoder` | The system gives no decoder now, for example in the background. Nothing is known against the film |
| `PackagerError.noMemory` | Nothing is known against the film |
| `PackagerError.noEncoder` | The system gave no encoder for ten seconds. Nothing is known against the film |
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
  In the middle of a file such a piece has pictures twice, and `AVAssetExportSession` fails with -16364. So a clip for the
  trim screen is made by a film of its own (`ownForClip`), in one pass from the bytes that are stored, not from the pieces of the player.
- **`#EXT-X-START`** lets the player begin at the start position. Without it, it first loads the beginning of the film. There is one for
  the whole film, so when several places in a feed show it, the queue also seeks to a start at 0 (`mustSeek`).
- **A piece needs sound and pictures**, if the film has both. The player waits 15 seconds, skips to where both are, or ends
  the film. So `fill.c` adds silence, and pictures that stay.
- **Pieces of unknown length** are accepted, in chunks or until the connection closes.
- **An empty piece** is passed over. With a 404 for the last pieces the film ends with an error instead.
- **Behind the real end** of a film that states a wrong length, pieces are empty and the film ends normally. After a jump to
  there the player would wait for ever, so it gets one second of the last picture and then ends. When it already had the
  empty piece, it does not ask again: **send every jump through `PackagedFilm.reachable`**.
- **The player ends with the last time of decoding**, which is before the last pictures. The last one lasts longer for that.

**Whose piece is made first.** One at a time. A piece that the player asks for goes before all others, and what is in the works for
somewhere else is given up for it. Pieces for places in the stock (`buildAhead(from:)`) and those ahead of the player never do that. The next and
previous video still can when they get their player, if they are other places in the same film.

## Finding a place

| `places` | When | How |
| --- | --- | --- |
| `index` | The container lists its keyframes | Pieces begin at keyframes |
| `reader` | It does not, and FFmpeg can go to a time | |
| `search` | Transport and program streams, Flash, Matroska without an index | Go to a byte, look at the time there, correct |
| `share` | The times in the film cannot be trusted, for example two recordings in one file | The share of the bytes is the share of the time |

## The first picture without a player

A film in the stock needs its first picture, and should not take a player's place for it. `PackagedPicture` reads it from the header
and the first piece, which are MP4 fragments, and `FirstPicture` decodes it. That works where the piece begins with the picture that
is shown first. A piece between two keyframes has the pictures from the keyframe on in its last moment before the beginning, one unit
of the clock apart: then the film says that only a player can show it, and the queue primes it through one.

## Ahead of the player

Once a player has asked for a piece, the film makes what follows for 8 seconds (`keep(ahead:)`, more at double speed), and then
its first two pieces, with the lowest priority: the way back to the beginning is a search in some containers. Those two and the
two at the start position are never given up. A piece that the player asks for goes before all of this.

## Converting pictures

```
packets -> decoder (FFmpeg, dav1d) -> whole pictures (bwdif) -> size, shape, turn (shape.c) -> VideoToolbox (encoder.c) -> pieces
```

- **Pictures are pulled** (`painter.c`). Nothing is decoded while a place is searched, and never more than one picture beyond
  the piece. At most 16 pictures are in the encoder.
- **Every piece begins with a keyframe at exactly its beginning.** Where the film has no picture there, it is the one that is
  still shown. So pieces lie on an even grid, also with an index. The first one lasts 1.1 seconds, the others 2.
- **Half pictures** become whole ones from the first picture on that says it is interlaced. Whole pictures between them pass
  through as they are. The film keeps its number of pictures.
- **The size of what is encoded never changes**: square dots, upright, at most 1920x1080 (or 1080x1920). When the film
  changes its shape, there are black bars. The dots themselves are turned and stretched, so nothing depends on how
  the player follows notes about them.
- **Colours** keep their matrix. Films that do not say which it is are taken for SD (BT.601) below 720 lines, else for
  BT.709, as everywhere. Films with full range or RGB get the usual range.
- **Times**: AVI only counts pictures, and the first one is at zero. RealVideo stamps pictures between two others with a time
  that is wrong; the right one is read from inside the picture (`correct_real_time`).
- **After a jump** the decoder is a new one, because some old decoders stay at their end when they are only flushed. It gets
  the colour table again, which readers tell only once.
- **AAC, copied or converted, is stated 2112 samples later than it belongs** (`AAC_IS_EARLY_BY`). AVPlayer takes that many samples
  for the silence of an encoder in every fragmented film, also after a jump, whatever an edit list says. For HE-AAC it is more
  (`sound_look_at`): 2112 of the slow rate, which are 4224, when nothing says that it is HE-AAC, and 5186 when the header does. In
  one start of several, and after a jump up to the next piece, AVPlayer takes 4224 all the same: 20 ms late. Measured in AVPlayer
  on a Mac with AAC-LC of 22 to 48 kHz and HE-AAC (v1, v2, each way to say it) of 32 to 48 kHz: without this, sound was 44 to 132
  ms early, with it the beeps are on the flashes, as in the plain MP4 file. FFmpeg's own tools do not do that, so for them the
  pieces seem to have late sound. AC-3 needs nothing.
- **Copied sound has no holes** (`fill.c`), for the same reason and in the same way as in `docs/indexed_films.md`: AVPlayer closes
  every hole until the next jump. Silence is counted so that the next real packet comes nearest to its time, and that packet is
  moved by the rest. Pieces are made in any order and have to fit, so all packets lie on one grid, which begins with the first
  sound of the film. Every packet states its own length: a last one that was stated 5 ms shorter was cut, in every piece. Four
  packets have to agree before anything is moved, because in recordings of broadcasts the times of single ones are off.
- **Converted sound** is laid exactly at its time after a jump. A distance that stays (more than 30 ms, four times in a row) is
  corrected, for example after the first packet of WMA.

`ConverterTurn` lets one film at a time convert, one piece at a time. The film on screen comes first and interrupts others;
among equals, one that takes longer than 4 seconds lets the others go first. A film that loses its turn lets go of decoder and
encoder, and so does a film beside the screen once it can start (`rest`). So a film that is not on screen keeps the turn when it
asks again within 60 ms, for at most 1.5 s in a row: preparing takes three turns (header and two pieces), and without that rule
eight films that prepare together build their decoders and encoders three times each. The film on screen and a clip that is
saved take turns piece by piece. `PackagedFilm.converterBytes` says how much memory
converting takes now, and `converterRoom` how much it can come to take: 16 MB and about 38 pictures, at most 160 MB. A clip is made
by a second film (`again(priority:)`), and what that one holds counts for the first (`converterBytesOfAll`). `FilmSessions`
reserves the difference at `MemoryLedger`, see [playback_methods.md](playback_methods.md). While the app is not on screen nobody converts, because the system takes encoders away. An encoder that
is lost all the same is replaced, and the piece is made again. So is one that says nothing for ten seconds, and one whose
pictures would not fit the header that the player has. When memory was missing, the encoder goes too, because it may have
lost a picture. That piece fails, AVPlayer asks for it again a second later, and it is made with a new one. What an interrupted piece left in the encoder is thrown away.

`PackagedPlaybackTests.tenOldKinds_shareOneTurn_withJumpsAndWaysBack` swipes through ten old kinds with one turn, jumps in each and goes
back to the one before. On a Mac, with small clips from a server beside the app, the first piece was there after 0.04 to 0.07 s and the
picture moved after 0.3 s, a jump took 0.4 s and so did a way back. The memory stayed within 10 MB.

Converted pieces are not kept on disk: the bytes of the film are, and converting them again is faster than playing.

Measured with `tools/film` on a Mac (Apple silicon, one film at a time):

| Film | Pictures per second | Most memory of the whole tool |
| --- | --- | --- |
| 640x480 MPEG-4, MPEG-2 interlaced, H.264 4:4:4, VP9 | 820-880 | 32-38 MB |
| 1280x720 VC-1, AV1 with dav1d | 385-405 | 68-74 MB |
| 1080x1920 MPEG-4 | 210 | 105 MB |
| 3840x2160 VP9, made smaller | 94 | 127 MB |

Every kind was compared with FFmpeg's own decoding, picture by picture. To do that again, run `tools/film FILE 0 FOLDER` and
put `init.mp4` and the pieces together; with `ALONE=1` it also writes each piece as after a jump, and with `BREAK=1` it takes
the encoder away again and again.
