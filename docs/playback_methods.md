# Playback methods

Most videos of the Internet Archive are played from their address. For some that is slow, silent, black or impossible, and the
app has other ways. The user never learns which one is used: there are no names, choices or messages for it, and every control
works the same.

## What is on

`PlaybackSwitches` is the one place, see "Switching a kind on". As of 27 December 2026, for release 1.2:

| Kind of film | | Why |
| --- | --- | --- |
| A file that its own address cannot play, tried in the other ways | on | Costs ordinary videos nothing that could be measured |
| `relabelled`: HEVC or H.264 with the mark hev1 or avc3 | on | Black without it |
| `silentSound`: MP3 in MP4 | on | Silent without it |
| `packagedCopy`: Matroska, transport streams and others | on | Did not play before |
| `packagedConvert`: AVI, Windows Media, Flash, Ogg, WebM, MPEG-1 and -2, RealMedia | on | Did not play before |
| Damaged films: only the end is left, the start is overwritten, or the index is missing | on, with their methods | Did not play before |
| `soundApart`, `heavy`, `largeIndex` | off | They play directly. On real films the index was not faster in four of five pairs |
| `proRes` | off | Not measured |
| Disc images | off | The packager has no reader for them |

## The methods

| Method | What AVPlayer gets | More |
| --- | --- | --- |
| `direct` | The address of the file | [preloading_and_cacheing.md](preloading_and_cacheing.md) |
| `indexed` | MP4 fragments that the app makes from the index of an MP4 or QuickTime file | [indexed_films.md](indexed_films.md) |
| `packagedCopy` | Pieces that the packager library copies out of another container | [packaged_films.md](packaged_films.md) |
| `packagedConvert` | The same with the pictures converted to H.264, one film at a time | [packaged_films.md](packaged_films.md) |
| `transport` | Lists of byte ranges. Measured, and not built | |

All but `direct` are "stored": the bytes come from `RangeStore`, and the pieces reach AVPlayer through `MediaServer` inside the
app, see [media_server.md](media_server.md). Damaged uploads are made whole on the way, see [damaged_films.md](damaged_films.md).
The packaged methods exist only when the library is part of the build (`PackagerLibrary.isIncluded`).

## From a video to its sources

`VideoResolver` gives each video a list of `PlaybackSource`, best first: a file, a method and the addresses. With direct alone the
list is what it always was. Otherwise `MethodRouter.routes` orders the methods of each copy by what `MediaKind` says about the file.

Within a rank the copies keep their order, with one exception: what is packaged only after the file itself has failed comes after
the direct and indexed ways of all copies of that rank. A favorite keeps the file that was saved as its first copy, and when that
one does not play, the item's other copies start in under 2 s, where packaging the first one took 4 to 5 s.

| Field | Direct source | Stored source |
| --- | --- | --- |
| `directURL` | One server | None |
| `mirrors` | None | All servers and the permanent address |
| `id` | Method, file and address | Method and file |
| `needsPieces` | No | Whether AVFoundation cannot read the file itself, so trimming needs pieces |

A slot keeps failures by `id`, and `tried` by file: the methods that failed with all they needed. A failure of one method never
counts against another. A file is set aside when every method that it has a source for has failed.

`CachedVideo.asset` of a stored source is a placeholder that cannot load anything. Code that forgets to ask the session for its
asset fails at once. The stored address of a favorite is always the permanent one, as before.

## The session and who owns it

`FilmSession` is one file in one method: its film (`IndexedSession` or `PackagedFilm`), the pieces in memory and one port of
`MediaServer`. `FilmSessions` hands the same session to everybody who asks for that file and method, so a list that has a video
twice loads it once.

- An owner calls `retain()` once and `release()` once. Owners are slots, rivals, list rows and the trim screen. The last release closes the port, ends
  the film and then its file in the store. What is on disk stays.
- Every `AVPlayerItem` gets an asset of its own. The data is in the session, not in the asset.
- `PlaybackQueue.setSource` is the only place that gives a slot a source, besides `QueueSlot.share`. A stored source gets its
  session there. `releaseData()` and `discard` give it back.

## In the queue

What a stored slot does differently is in `PlaybackQueue+Films`.

- **Open before the player.** AVPlayer gives up on a film that does not answer within 20 seconds, so a slot loads without a player
  until `FilmSession.asset()` returns. Errors of that time go to `filmFailed`.
- **Ready by what the store holds.** AVPlayer expects to keep up after one piece, which says nothing. A film is ready with 3
  seconds and two pieces without a gap, or everything to the end, and a decoded picture.
- **Little ahead in the player.** `preferredForwardBufferDuration` is 3 s. The store loads further ahead, for the film on screen up to
  three fragments at the same time (`IndexedSession.mostJobs`). One after the other, a film of 10 Mbit/s came no faster than it played.
- **Starved is not failed.** While a piece is missing that somebody asked for, the video is late: no deadline runs, no nudge, no
  attempt is counted, and an item that ends then gets a new one at the same place (`EVT slot_starved`). In Home it is slow like
  any other, so ready videos can go ahead of it.
- **A piece that cannot be made is not awaited.** The film has failed then, as soon as its player needs that piece, and the slot goes on at
  the same place in the next way (`leavesBrokenFilm`).
- **Stuck with everything there** is a failure of the method: nothing comes for a piece with nonsense in it.
- No server rival and no small copy: the store changes servers for each range, and holds the data itself.
- **Primed without a player.** A film further away gets its first pieces and its first picture from `FilmSession.prepare`. It
  takes no decoder and no player's place. A swipe then finds the exact picture that the player starts with. When only a player can
  decode the picture, the film is primed through one, like a file. So is a packaged film that begins between two keyframes: its
  first piece then holds the pictures from the keyframe on, for decoding only (`PackagedPicture`).
- **Whatever piece the player is in, the queue asks for what a start there needs** (`buildWhereItIs`). A player with one piece wants
  no more, and a piece that nobody asked for is not late.
- **A method beside the first** (`startMethodRivalIfStarved`): when a direct load is open and has received 5 seconds' worth of bytes with
  nothing loaded, as with sound far from the picture, the indexed film starts beside it. The first that can play is used.
- **A look into the file** (`FilmProbe`, `PlaybackQueue+Probe`): about 64 kB, one file at a time, only while everything near the screen has
  what it needs, and only with a stored method switched on. A video that has shown nothing yet changes to the best way at once.
- **What the player read itself** (`leaveMislabelledFile`): a file with the mark `hev1` or `avc3` opens and then shows nothing. Its
  player knows the mark when it has opened the file, mostly before a look had its turn. The video then goes on in its next stored
  way, without the wait for a picture and without a failed attempt.
- **List rows** open and prepare the film and hand their place among its owners to the slot. Rows of files hand over their players.
- **The background.** `LostArchiveTVApp` suspends and resumes `FilmSessions`. After every absence each film gets a new player at the same
  place, because nobody can tell which player had asked a closed port. The last picture stays until the new one shows something.
- **A film that stands still keeps its picture.** When its item dies while it waits, the last picture stays until the next one has one.
- **New addresses.** The store goes on with those of the latest lookup, also for a film that is running (`RangeStore.use`).
- **Another network and a media services reset** leave the film alone. The store starts over piece by piece.
- **Memory.** A session counts once, however many slots show it. The store is a holder of its own at `MemoryLedger`, with at most a
  quarter of the budget and 48 MB. A film of 4 Mbit/s and more that has not loaded yet counts as 16 seconds at its bit rate, at most
  24 MB, so the memory decides how many heavy ones wait in the stock, and not a count. After a memory warning films without a
  player give up their pieces and load again, mostly from disk.
- **Converting** takes 30 to 160 MB beside the videos while it runs, by the size of the pictures. `FilmSessions` reserves that at
  `MemoryLedger` when such a film is asked for, before anything is taken, so the queues let go of videos first. What the converter
  holds counts with the rest of the app, and the reservation falls by it. One film converts at a time (`ConverterTurn`), so the
  largest film counts once, however many wait.
- **Double speed** loads 16 s ahead instead of 8, and 6 s in the player instead of 3.

`FilmFailure` translates what a film or the store throws:

| Error | What happens |
| --- | --- |
| The film cannot be played this way | The next method, at once |
| Every server refuses or lacks the file | As for a direct video, see "When the queue stops trying" |
| The file is another one than the metadata say | One fresh lookup without a mark against the method |
| No memory, or no encoder | Wait, without a mark against the method |
| The app left the screen, or the task was cancelled | No failure. Opened again on return |

No error of a film, the store or the server in the app is proof against a video.

## What differs for the user

- **Trimming** a film that AVFoundation cannot read gets an ordinary MP4 with the pieces of up to 10 minutes around the playhead,
  its times starting at 0 (`ClipFile`). Its timeline then covers that part only. Every other video is downloaded whole, as before.
- **AirPlay.** An Apple TV cannot reach a server inside the app, so a stored film keeps its picture on the phone
  (`allowsExternalPlayback = false`) and sends the sound to the route. While AirPlay is in use, the router puts direct first where
  it can (`ExternalRoute`). When AirPlay starts, the videos that are looked up already follow, the one on screen at the same place
  (`PlaybackQueue+Route`). When it ends, only those that have not loaded change back. A loudspeaker with AirPlay looks like a television to
  the app, so there too direct goes first. A film with no direct way stays on the phone.
- **Now Playing** is the same: every item gets the video's title as `externalMetadata` (`setTitle`). Without it the system had none for
  most files and for no list of pieces. Read from the log of `mediaremoted` in the simulator, not checked on a phone.
- **VoiceOver** says the same for both: Loading, Playing, Paused, Not available. `PlayerAccessibilityTests` compares them.

## The switches

`PlaybackSwitches` is the one place. `methods` enables methods. `indexed` holds the kinds of film for which fragments from the
index go before the file itself: `soundApart`, `heavy` (from 8 Mbit/s), `largeIndex` (5 MB and more), `relabelled`,
`silentSound`, `proRes`. With `.indexed` enabled and no cause, it is only what follows a direct source that failed.

In a Debug build, `-Methods direct,indexed` and `-Indexed soundApart,heavy` replace the two sets, and `-HeavyFrom 4`
makes films heavy from 4 Mbit/s on.

One row is switched on at a time, in this order: fallback only, `soundApart`, `heavy`, the band from 4 Mbit/s, `largeIndex`,
those that need to know more than the metadata say, then packaged copies, converting and damaged films. Before a row is on:

1. Its clip test in a queue fails with the switch off and passes with it on.
2. With `-Methods direct` the new build is no slower than the old one (gate F), and swipes to prepared stored videos land in time.
3. On real examples the new method is better, picture and sound, in four of five pairs, or plays all five where direct plays none.
   Count the pictures, not only the time: when an interleaved file comes too slowly, AVPlayer goes on with the sound and leaves the
   picture standing, and its clock runs on.
4. Trimming works for it, and it survives the background.
5. With a real Apple TV: a video that plays when AirPlay starts, and the next ones, show their picture on the television. No simulator can
   show that.

## Before a release

A release contains FFmpeg and dav1d (`Packager.xcframework`), whether a method that uses them is on or not. Two things block it:

1. **The licences are in the app.** `LostArchiveTV/NOTICE.md` goes into the bundle, and Settings > About > Acknowledgements shows it when the
   library is there. `PackagerLibraryTests` checks the text, and `scripts/testflight.sh` stops when the archived app has not the same file.
2. **The source is published.** The LGPL wants the exact source of the FFmpeg in the app to be available from us, not only from its authors:
   attach the two archives that `ThirdParty/sources.lock` names to the release on GitHub, next to the tag that the build was made
   from. The tag has the build script and the replaced files. Nobody has done this yet, and no script checks it. A TestFlight build for
   people outside the team counts as a release too.

## Sound that the player leaves out

Nothing fails when AVPlayer has no use for the sound of a file, so no fallback would ever come (`PlaybackSource.isSilent`). With
`silentSound` on, a look into the file finds MP3 in MP4. A video that plays by then keeps its player: the film starts beside it at the same
place (`giveSound`) and takes over when it can play, so the seconds since then are shown once more. One that is left before that has the
film on the next visit. The mark of MP3 also stands for MPEG-1 Layer II, which only the first packet tells. Such a film refuses to open,
and the video stays silent. About half of the real files with the mark were of that kind.

## Which file of an item

The switches do not change which videos an item has, but this version does, also with only `direct`. Release 1.2 took `X_64kb`, `X_256kb` and
`X_edit` beside `X` for videos of their own. They are now the last copies of `X` when the metadata give them a format that only such
copies have (`PlayableFileSelector.soundApartFormats`), or a length within 2 % of that of `X`. Any other upload with such a name stays a video
of its own, because it can be a shorter cut. `MethodRoutingTests` compares the choice with a list written down from release 1.2.

### Kinds that iOS does not play itself

Films in other containers count as videos as soon as a packaged method is switched on (`PlayableFileSelector.isPlayable(_:_:)`). Whoever chooses files passes
the settings along, so Home, presets, Search, Similar and favorites follow one rule. Without the settings, as in the download for the
trim screen, only files that iOS plays count.

| Switched on | New kinds |
| --- | --- |
| Neither packaged method, also with `.indexed` | None |
| `.packagedCopy` | Matroska, transport streams, QuickTime files that are not named `.mp4`, 3GP |
| `.packagedConvert` | The same, and WebM, AVI, Windows Media, Flash, Ogg, MPEG-1 and -2, RealMedia |

- The guess is made from format and name. A `.mkv` whose pictures would have to be converted is offered with `.packagedCopy` alone too, and set aside
  when it was tried. An AVI or WebM file waits for `.packagedConvert`, also when its pictures could be copied.
- The Archive calls pictures "MPEG4" and "h.264" in whatever file they are, and the release offers every file with such a word. When
  the name says AVI, DivX, Windows Media, Flash, Ogg, MPEG or RealMedia, the name is believed, and with `.packagedConvert` on the film
  is converted at once. Sent to the player first, each such film kept a player busy until it gave up, and in a feed of them 183 of
  208 swipes found a film that was not prepared. Without `.packagedConvert` such a file is taken for what its word says, as in the release.
  A name that lies the other way (an AVI named `.mp4`) still goes to the player first and is found by the probe or by its failure.
- An upload of such a kind beside a copy that iOS plays is no video of its own. It is the last copy, for when the others fail.
- RealMedia counts only when the item has no other video: it is nearly always a tiny copy.
- Sound files are none of these ("Ogg Vorbis"). An item without a video is known from its list of files, and nothing is loaded for it.
- Disc images have a switch of their own, `offersDiscImages`, which is off. The packager has no reader for them.

### Items that are never played

`BlockedItems` names 29 items by their identifier: 21 that are not suitable for the app, and 8 disc images that nobody has looked at. None has a
file that iOS plays, so blocking them took nothing away. `VideoResolver` refuses them before it asks the Archive anything, and the queue passes
them over like a video that this build cannot play. Home does not pick them, Search and Similar do not list them, and a favorite keeps its
place and shows that it is not available. To let one in again, delete its line.

## A feed of stored films only

When every video of a feed is a stored film, nothing is ready as cheaply as a direct video, and the stock has to be kept by the
films themselves. Four rules do that. Measured with `swipetest.py run --fixed --kinds soundApart,largeIndex,heavy,relabelled
--methods direct,indexed --indexed soundApart,largeIndex,heavy,relabelled` in the simulator, 24 of 156 swipes landed on a film
that was not prepared before them, and none after.

- Heavy films are limited by memory like all others (see Memory). With a count of two, the others waited with nothing loaded.
- A film that is being prepared finishes when the stock becomes smaller again after a run of flicks (`stockWindow`), as long as it
  is within the widest stock. Otherwise what had arrived for it was thrown away and asked for again at the next flick.
- `RangeStore` leaves a server that sends less than a quarter of what requests usually bring, when the film has another address
  (`lateAfter`, `lateShare`, `slowFor`). A few films on such a server held most connections and most of the `mostPreparing` places.
  Until a few requests have shown what is usual, `expectedSpeed` and `expectedAnswer` stand in for it, because the first film after the
  launch is the one that somebody looks at. The servers are asked in the order of `ServerRecord`, as for the player.
- A film whose servers have been silent for 8 seconds leaves its place among the `mostPreparing` to another one (`silentAfter`), and in
  Home it goes back to the feed after a while.

## Not connected yet

As of 27 December 2026:

- `transport` is not built.
- Pictures in MPEG-4 Part 2 with MP3 in MP4, and MPEG-1 Layer II in MP4, play neither directly nor from the index.
- Everything was measured in the simulator. Nothing of it has run on a phone or with an Apple TV.

## Tests

`StoredQueueTests`, `FilmSessionTests`, `FilmSessionsTests`, `MethodRoutingTests`, `MethodRouterTests`, `PlaybackSwitchesTests`,
`OfferedKindsTests`, `BlockedItemsTests`, `DamagedQueueTests`, `StoredTrimTests`, `StoredPrimingTests`, `StoredMemoryTests`, `StoredRecoveryTests`, `PackagedQueueTests`, and for the parts below them `IndexedSessionTests`, `StoredFilmTests`, `MediaServerTests`, `RangeStoreTests`
and the packaged and damaged suites.
