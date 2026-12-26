# Playback methods

Most videos of the Internet Archive are played from their address. For some that is slow, silent, black or impossible, and the
app has other ways. The user never learns which one is used: there are no names, choices or messages for it, and every control
works the same.

**Everything but direct is switched off.** `PlaybackSwitches` enables `.direct` alone, so the router is not asked, no film is
opened and the app plays as it did before. What is described here runs in tests, and in a Debug build started with the arguments
below. "Not connected yet" at the end says what is missing.

## The methods

| Method | What AVPlayer gets | More |
| --- | --- | --- |
| `direct` | The address of the file | [preloading_and_cacheing.md](preloading_and_cacheing.md) |
| `indexed` | MP4 fragments that the app makes from the index of an MP4 or QuickTime file | [indexed_films.md](indexed_films.md) |
| `packagedCopy` | Pieces that the packager library copies out of another container | [packaged_films.md](packaged_films.md) |
| `packagedConvert` | The same with the pictures converted. The queue cannot open these yet | [packaged_films.md](packaged_films.md) |
| `transport` | Lists of byte ranges. Measured, and not built | |

All but `direct` are "stored": the bytes come from `RangeStore`, and the pieces reach AVPlayer through `MediaServer` inside the
app, see [media_server.md](media_server.md). Damaged uploads are made whole on the way, see [damaged_films.md](damaged_films.md).
The packaged methods exist only when the library is part of the build (`PackagerLibrary.isIncluded`).

## From a video to its sources

`VideoResolver` gives each video a list of `PlaybackSource`, best first: a file, a method and the addresses. With direct alone the
list is what it always was. Otherwise `MethodRouter.routes` orders the methods of each copy by what `MediaKind` says about the file.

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

- An owner calls `retain()` once and `release()` once. Owners are slots and the trim screen. The last release closes the port, ends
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
- **Little ahead in the player.** `preferredForwardBufferDuration` is 3 s. The store loads further ahead.
- **Starved is not failed.** While a piece is missing that somebody asked for, the video is late: no deadline runs, no nudge, no
  attempt is counted, and an item that ends then gets a new one at the same place (`EVT slot_starved`). In Home it is slow like
  any other, so ready videos can go ahead of it.
- **Stuck with everything there** is a failure of the method: nothing comes for a piece with nonsense in it.
- No server rival and no small copy: the store changes servers for each range, and holds the data itself.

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
  it can (`ExternalRoute`), for videos looked up from then on.
- **Now Playing.** Here the two differ today. In the simulator (iOS 27.2, 26 December 2026) the system had no title for a direct
  MP4, also when the file carries one of its own. A stored item gets the video's title as `externalMetadata`, and the system has
  that. Read from the log of `mediaremoted`; `MPNowPlayingInfoCenter.default()` stays empty for both, and the simulator's lock
  screen showed no player for either. Not checked on a phone.
- **VoiceOver** says the same for both: Loading, Playing, Paused, Not available. `PlayerAccessibilityTests` compares them.

## The switches

`PlaybackSwitches` is the one place. `methods` enables methods. `indexed` holds the kinds of film for which fragments from the
index go before the file itself: `soundApart`, `heavy` (from 8 Mbit/s), `largeIndex` (5 MB and more), `relabelled`,
`silentSound`, `proRes`. With `.indexed` enabled and no cause, it is only what follows a direct source that failed.

In a Debug build, `-Methods direct,indexed` and `-Indexed soundApart,heavy` replace the two sets.

One row is switched on at a time, in this order: fallback only, `soundApart`, `heavy`, the band from 4 Mbit/s, `largeIndex`,
those that need to know more than the metadata say, then packaged copies, converting and damaged films. Before a row is on:

1. Its clip test in a queue fails with the switch off and passes with it on.
2. With `-Methods direct` the new build is no slower than the old one (gate F), and swipes to prepared stored videos land in time.
3. On real examples the new method is better, picture and sound, in four of five pairs, or plays all five where direct plays none.
4. Trimming works for it, and it survives the background.

## Not connected yet

As of 26 December 2026, on the branch where the parts are joined:

- `FilmSessions.suspend()` and `resume()` are not called, so the app does nothing for films when it leaves the screen, and
  `reconnect` and a media services reset treat a stored slot like a direct one.
- `FilmSessions.setBudget` and `memoryIsTight` are not called, and two slots on one film count its pieces twice.
- A stored video is primed through a player, not without one. A starved item is opened anew rather than renewed.
- No method starts beside a slow one, `MediaProbe` is never called (so only the metadata say what a file is, and the causes that
  need more never apply), and list rows do not prepare stored films.
- `FilmSessions` opens no film for `packagedConvert`.
- Double speed does not make a film load further ahead.

## Tests

`StoredQueueTests`, `FilmSessionTests`, `FilmSessionsTests`, `MethodRoutingTests`, `MethodRouterTests`, `PlaybackSwitchesTests`,
`StoredTrimTests`, and for the parts below them `IndexedSessionTests`, `StoredFilmTests`, `MediaServerTests`, `RangeStoreTests`
and the packaged and damaged suites.
