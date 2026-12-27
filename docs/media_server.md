# The Media Server: Films in Pieces for AVPlayer

Some films cannot be given to AVPlayer as an address of the Internet Archive. The app makes small fragments of them and hands
them over from a web server inside the app, on 127.0.0.1. The code is in `LostArchiveTV/Services/Media/`.

The queue and the trim screen use it through `FilmSession`, see [playback_methods.md](playback_methods.md). The methods that need
it are on, see "What is on" there: each film in pieces opens a port of its own on 127.0.0.1, which only this device can reach, and
closes it with its last owner. An ordinary video opens none.

## Parts

| Type | Task |
| --- | --- |
| `RangeStore` | Loads ranges of films from the Archive, whatever the servers do. Knows nothing about players |
| `ServedMedia`, `MediaAnswer` | What a film answers for a file name: a type, a length if known, and bytes that may come later |
| `MediaServer`, `MediaPort`, `MediaConnection` | The server. A port for each film, a secret in each address |
| `FragmentPlaylist` | The list of all fragments, with an end |
| `PieceLedger` | Which pieces are complete, and which are awaited. A piece that is gone from memory counts until a player asks for it again (`dropped`) |
| `StoredFilm` | A film that makes its pieces from the store |
| `StoredFilmPlayback` | Assets, readiness and new items for a `StoredFilm` |

## How AVPlayer treats a slow server

Measured on 25 December 2026 with real players in the simulators of iOS 27.2 and 26.2, and on macOS 27.2. All three gave the same
results unless noted. The film was 120 s of H.264 and AAC in fragments of 4 s, 600 kbit/s. Each case was run once or
twice. No iPhone was used.

### A late piece

| What is late | By | Result |
| --- | --- | --- |
| Headers of a fragment or of the header file | 5, 15, 30, 60, 120 s | The player waits, asks once, and goes on by itself within 0.4 s of the bytes |
| Body, with the headers sent at once (with or without a length) | 5, 15, 30, 60, 120 s | The same. When the headers come makes no difference |
| Second half of a body | 5, 15, 30, 60, 120 s | The same |
| Any of these, without a single byte | over 300 s | The request ends after 300 s of silence with -1001, and the item is dead |
| One byte a second, then the rest | 400 s | The player waits. Only silence counts |
| **The playlist** | over 20 s, also with a byte a second | **The item fails after 20 s** (-1008, below it -12884) |

### A server that breaks off or refuses

| Answer to a fragment | Result |
| --- | --- |
| Connection closed, half way or at once; 500; 503 | Asked again after 1, 3, 6, 10, 15, 20, 25 and 30 s, then the item is dead |
| **404** | **The player passes over the fragment without stopping.** Only the error log has it |
| 503 for the playlist | Fails at once |

### A fragment with nonsense in it

| What | Result |
| --- | --- |
| Pictures and sound are nonsense, their description is right | The item is dead at once, with -19602 of `CoreMediaErrorDomain` |
| All of it is nonsense | **No error at all.** The player waits for ever, or pauses itself when it gets there |

So a player that has all it needs and still does not start or go on is a failure of the method too, and somebody has to
measure the time. macOS only.

### A dead item

- If it had not started, its status is `.failed`.
- If it had, **its status stays `.readyToPlay`**. The player pauses itself and `failedToPlayToEndTimeNotification` is posted, with
  an error of `NSURLErrorDomain`. `play()` makes it wait for ever without asking the server. A seek to the same place
  does not help either.
- So a new item is needed.

### A source at half the bit rate

| Setting | Ready after | Then |
| --- | --- | --- |
| Default | **113 s on iOS 27.2, 139 s on 26.2**, with 52 and 64 s of film loaded. A source as fast as the film: 57 and 69 s | plays through |
| Default, first two fragments at once | under 1 s | stops at their end, and then waits as long as above |
| `preferredForwardBufferDuration = 3` | 9.5 s, with the first fragment | goes on after each fragment |
| `playImmediately(atRate:)` every 2 s | 9.5 s | the same |
| `automaticallyWaitsToMinimizeStalling = false` | like the default | the clock never moves |

`isPlaybackLikelyToKeepUp` is true with one fragment when the rest is far away. It says nothing.

### Many films at once

All players of an app together open only a few connections to one port. With twelve films on one port, whose pieces were held
back for up to 30 s, a film without any delay started after 20 s. With a port for each film it started after 0.3 s.

## The rules that follow

1. **A port for each film.**
2. **The player gets the address only when the playlist can be answered at once.** `StoredFilmPlayback.asset()` calls `open()` first.
3. **A piece is answered at once**, with its length where that is known, and its bytes when they are there. An unknown length is
   sent in chunks. The headers could as well wait, but so a broken-off piece is always noticed.
4. **Never an error for a late piece, and never "not found" for one on the list.** When a piece can never be finished, the
   connection is closed, and the reason comes from the store.
5. **`preferredForwardBufferDuration` is 3 s.** The store loads ahead.
6. **The store decides what is ready**: three seconds and two fragments without a gap, or everything until the end.
7. **A late film is starved, not broken.** While a piece is missing that somebody asked for, no error of the player counts as an
   attempt. `renewal(after:at:)` waits for the bytes and gives an asset for a new item at the same place.
8. **The playlist names all fragments and has an end** (`EXT-X-PLAYLIST-TYPE:VOD`, `EXT-X-ENDLIST`). The player then knows the
   length, and a jump asks only for the fragments at its goal.

## The background

`MediaServer.suspend()` closes all ports, `resume()` opens them again and names the films that did not get their old port back.
Those need a new asset. An item that had everything it needed, or was interrupted for less than 30 s, plays on. Any other is
dead and is renewed.

## For the queue

The queue does not use `StoredFilmPlayback` itself: `FilmSession` holds one, shares it between its owners and hands out the assets.

```swift
let playback = StoredFilmPlayback(film)
let item = AVPlayerItem(asset: try await playback.asset())
StoredFilmPlayback.configure(item)
// Instead of SlotReadiness.isReady(snapshot):
playback.isReady(snapshot, at: seconds)
// Before counting lateness, nudging, or starting a rival:
playback.isStarved(at: seconds)
// On `.failed` and on failedToPlayToEndTimeNotification:
if let asset = try await playback.renewal(after: error, at: seconds) { /* new item, same place, no attempt counted */ }
else { /* this method has failed for this file */ }
// Neither starved nor moving nor failed for some seconds: failed as well, see "A fragment with nonsense in it"
playback.end()
```

`renewal` can wait for minutes. Cancel its task when the slot goes.

## Tests

`MediaServerTests`, `PieceLedgerTests` and `StoredFilmTests`. The last one plays a generated film through a misbehaving web server,
the store, the media server and AVPlayer.
