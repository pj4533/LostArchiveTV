# Preloading and Caching

Every feed (Home, Search, Favorites, Similar) has one `PlaybackQueue`. It owns the videos, their players and their
order. Nothing else creates a player for a feed, and everything on screen about loading is read from it.

The rules it follows:

- A swipe is never refused, in either direction, except at the end of a list.
- A slow video keeps its place and keeps loading. Only a video that is proven unplayable is passed over.
- "Ready" has one meaning everywhere: the swipe, the coloured edge, the buffer display and the log. The edge and the
  display also count a primed video, see below, and the log marks it with `primed=true`.

## The parts

| File | What it does |
| --- | --- |
| `PlaybackQueue` | What views see, moving, pausing, recovery, the clock |
| `PlaybackQueue+Planning` | Which videos come next, and which of them load |
| `PlaybackQueue+Loading` | Lookup, player, retries, deadlines |
| `QueueSlot` | One place in the feed: its video, player, state and playing position |
| `FeedSource` | Where entries come from. `RandomFeedSource` for Home, `ListFeedSource` for the lists |
| `VideoResolver` | From identifier to playable video: file choice, addresses, start position |
| `SlotReadiness` | The one rule for "ready" |
| `PlayerItemObserver` | Watches one player item, and looks for its first picture |
| `ServerRecord` | Which servers were faster lately |
| `PlaybackQueue+Race`, `RivalLoad` | A second source for a load that is late |
| `RowPreparer`, `AssetPrimer` | Look up and prime the videos of the list rows on screen, before one is tapped |
| `VideoPicture` | The first picture of a video as a small JPEG, shown while it has no player |
| `ConnectivityMonitor` | Network conditions as a stream, so tests can supply their own |
| `QueueFeedViewModel` | Connects a queue to the app. Subclasses: `VideoPlayerViewModel`, `ListFeedViewModel` |
| `QueuePagerView` | The pages and the swipe gesture |

## Life of a slot

`idle` → `resolving` (metadata lookup) → `buffering` (has a player) → `ready`

A slot further away is **primed** instead: a player loads about 5 seconds of video, then it is released and the asset
kept. The slot is `idle` again with `isPrimed` set. The next player on that asset starts at exactly the same place
(`primedTime`) and is ready in a few tenths of a second without the server. Starting at another keyframe nearby, or with
less than about 5 seconds, it has to wait for the server again.

A primed slot also keeps the picture it will start with (`picture`), or the one where the user left it. Its page shows that
instead of the small blurred still, so nobody sees whether a page has a player.

- `waiting`: every source failed, and another round follows.
- `unavailable`: proven unplayable, for example removed from the Archive. Home drops it. A list shows a message.

A slot is ready when its item can play, it is at its start position, at least 3 seconds are loaded (or AVPlayer says
it will keep up), and a picture was decoded at that position. The same holds for a slot that gets primed. Loaded data alone
is no proof: an upload that broke off counts as loaded beyond its end, and with rare keyframes the picture can need data
from minutes before.

The observer attaches a video output to the item before the first seek. It makes a paused player decode without a page.
It also makes the seek go to a keyframe: a player that shows its pictures to nobody goes to the exact place instead, and
then the picture comes late.

It comes off again once there is a picture. With it the player counts two seconds less as loaded, and copying pictures
costs processor time. Not while playback starts, though: the player would begin again, up to 0.3 seconds later
(`playbackStarts()`). And it must not come off during a seek: that seek never calls back, and whoever waits for it hangs. So the
queue seeks through the observer while a video loads, and calls `handOver()` before the trim screen takes the player.

AVPlayer reports no error for a file whose picture it cannot decode: the clock runs over a black screen. When everything is
loaded and no picture comes for 3 seconds, the queue starts the video at its beginning. Without a picture there, it tries
other copies, and otherwise calls it unavailable (`noPicture`). [clip_types.md](clip_types.md) lists the kinds of files that
need special care.

## What is loaded

| | Wifi | Expensive, such as cellular | Low Data Mode |
| --- | --- | --- | --- |
| Loaded in the direction of travel | 3 | 2 | 1 |
| Loaded on the other side | 2 | 2 | 2 |
| Primed up to this place, direction of travel / other side | 12 (16 while flicking) / 8 | 4 / 4 | none |
| Loads at a time | 5 | 2 | 1 |
| Next and previous give their players up | never | 2 seconds after the last swipe or touch | once they are ready |
| List rows primed | 8, 3 at a time | none | none |

- A load takes 2 to 6 seconds and a quick swipe half a second, so quick flicks live on the primed stock. Priming begins when
  the first video plays.
- At launch the first video that is ready is shown, so the first five all take part.
- Archive.org often gives each connection only 0.2 MB a second, so after 2 seconds a load makes room for another one. On
  cellular it is only one while the video on screen is still loading.
- After 6 seconds of loading a video is slow. Others load beyond it, and it goes on loading next to them. In Home, a
  video that is ready or primed may move in front of a slow one, unless a finger is on the screen.
- A list that is shorter than the stock comes round. A video that is in it twice is loaded once, and both places share the
  asset. So it goes on where the user left it.
- 50 places on each side are remembered with their position.

### Who may keep a player

A paused player goes on downloading, up to about 33 MB for each asset. `preferredForwardBufferDuration`,
`forwardPlaybackEndTime` and `cancelLoading()` make no difference for these files. Only letting go of the player stops it.

- There are never more than 10 players (`mostPlayers`), because each may take a decoder. Neighbours go first, and loads
  further away wait.
- A neighbour with more than 16 MB (`fullBytes`) rests: it gives its player up and is primed. On wifi, next and previous are
  excepted. They hold little compared with everything else, and are the first a swipe needs.
- Where data costs money, every neighbour rests once it is primed, and next and previous after the dwell. When a finger
  touches the video they get their players back at once, so they are about ready when it lets go.

### What waits until a swipe is over

A landing has about one frame. Whatever is not needed for it waits, because it froze the pages for up to 140 ms:

- AVKit's controls go to the new page once the pages are at rest, and pages further away are built after that.
- The forward buffer. Setting it makes the main thread wait for a player that has just started or stopped. The video on
  screen gets its own 0.6 s after the last swipe, and the one that was left 0.5 s later, also while swiping goes on.
- Never ask a player for its time or loaded ranges in a view that is drawn during a swipe.

### Memory

- All videos of a queue may hold 165 MB together (`mostBytes`). What an asset holds is about what it has downloaded. The ones
  with a player go first, then the nearest. One that is dropped keeps its place, details and position. A quarter
  more is allowed before something is dropped, so that nothing is loaded and dropped in turns.
- While a list plays, Home keeps one player, and the data of the next and previous videos only when it is little (`rest()`).
  Those two load again as soon as the list's player closes (`prepareReturn()`), the others when Home is back on screen.
- The app acts as after a memory warning when it uses more than 600 MB, or when less than 300 MB are left for it.
- After a memory warning only the nearest videos stay loaded. The usual number of players comes back after a quiet
  minute, and the data of videos without a player after another one.
- When the device runs out of decoders (`noResources`), only one video on each side keeps a player for half a minute, and
  the video that failed is tried again. `decodeFailed` can mean the same, so it counts against a video only when it
  happens again with that much room.

`PlaybackQueue.Configuration` holds these numbers and all deadlines.

## Addresses and retries

Most items are on two servers, their own and one with a copy (`alternate_locations`). A video streams from the group of
servers that was faster in the last minutes, then from the other. A load that takes twice as long as usual, and at least 3
seconds, gets a rival from the other server. The first that can play is used. [clip_types.md](clip_types.md) has the numbers
and limits. The permanent `archive.org/download/` address is the last one for each file, because its redirects are slow,
and the only one that is ever stored (favorites).

A server that hangs is left for the other one at once. In other cases the queue first looks the item up again. When every
source has failed, it waits and starts another round, from the beginning of the video if it never showed a picture. Position
and place are kept otherwise. Long videos get more time to open, because their index is large, and arriving bytes count as
progress even when nothing can be played yet.

The login cookie goes only to archive.org hosts over HTTPS, see `ArchiveAddress`.

## Recovery

| What happened | What the queue does |
| --- | --- |
| Network lost | Ready videos go on. Nothing counts as slow or late. A video that stops on screen shows the offline message. |
| Network back, or a change between wifi and cellular | Whatever received nothing for a second starts again on a new connection. |
| App in the background | Everything pauses. After more than 4 seconds, unfinished loads start again on return. |
| Another preset | The old next videos stay until there are new ones and no finger is on the screen. |
| Trim, settings | Pause with a reason (`setPaused(_:reason:)`). Reasons can overlap in any order. |
| Phone call | The video goes on afterwards, unless the user had paused it. |
| Media services reset | Players are rebuilt. |

## What the user sees

- The coloured edge (`PreloadingIndicatorManager`) is green exactly while the next video is ready. It follows the
  Home queue, or the queue of the list player while that is open.
- The buffer display (Settings, "Show Buffer Indicators") shows previous, current and next. Yellow and green mean
  ready. Orange and red mean loading.

## Checking it

`SwipeMetrics` logs lines that start with `EVT` in the `metrics` category: `landed`, `playing`, `ready`, `slot_slow`,
`slot_retry`, `slot_failed`, `rival_start`, `rival_end` and others. `scripts/swipetest.py` drives the app in the simulator and summarises them:

```bash
scripts/swipetest.py build
scripts/swipetest.py run --feed home --plan "n*30 p*10" --mode pace --every 2
```

`--network cellular` and `--network low` make a Debug build believe that it is on such a network.

The unit tests are in `PlaybackQueue*Tests`, `PrimingTests`, `ClipTypeTests`, `ServerRaceTests`, `RecoveryTests`, `HomeFeedTests`, `ListFeedTests` and
`RowPreparerTests`. They use real
players and a small local server that can be slow, silent or cut off.
