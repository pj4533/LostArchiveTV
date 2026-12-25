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
| `RowPreparer` | Looks up and opens the videos of the list rows on screen, before one is tapped |
| `ConnectivityMonitor` | Network conditions as a stream, so tests can supply their own |
| `QueueFeedViewModel` | Connects a queue to the app. Subclasses: `VideoPlayerViewModel`, `ListFeedViewModel` |
| `QueuePagerView` | The pages and the swipe gesture |

## Life of a slot

`idle` → `resolving` (metadata lookup) → `buffering` (has a player) → `ready`

A slot further away is **primed** instead: a player loads about 5 seconds of video, then it is released and the asset
kept. The slot is `idle` again with `isPrimed` set. The next player on that asset starts at exactly the same place
(`primedTime`) and is ready in a few tenths of a second without the server. Starting at another keyframe nearby, or with
less than about 5 seconds, it has to wait for the server again.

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
costs processor time. It must not come off during a seek: that seek never calls back, and whoever waits for it hangs. So the
queue seeks through the observer while a video loads, and calls `handOver()` before the trim screen takes the player.

AVPlayer reports no error for a file whose picture it cannot decode: the clock runs over a black screen. When everything is
loaded and no picture comes for 3 seconds, the queue starts the video at its beginning. Without a picture there, it tries
other copies, and otherwise calls it unavailable (`noPicture`). [clip_types.md](clip_types.md) lists the kinds of files that
need special care.

## What is loaded

- 3 videos in the direction of travel, 2 on expensive networks such as cellular, 1 in Low Data Mode. 2 on the other side.
- On wifi, videos up to 12 places away in the direction of travel are primed (16 while the user flicks), and up to 8 on
  the other side. A load takes 2 to 6 seconds and a quick swipe half a second, so quick flicks live on this stock.
  Priming begins when the first video plays, and costs about 2 MB of data each.
- A paused player goes on downloading for minutes. `preferredForwardBufferDuration` makes no difference for these files.
  That is why videos further away do not keep one.
- Five videos fill their first buffer at a time. Archive.org often gives each connection only 0.2 MB a second, so after
  2 seconds a load makes room for another one, up to 12 together. On cellular it is two, or one while the video on screen is still
  loading. In Low Data Mode it is one.
- On cellular nothing is primed. The next video after the ones with players has its file opened, about 1 MB.
- The rows of a list on screen are looked up and opened too, three at a time, except on metered networks.
- After 6 seconds of loading a video is slow. Others load beyond it, and it goes on loading next to them. In Home, a
  video that is ready or primed may move in front of a slow one, unless a finger is on the screen.
- Players further away are released. Data of the nearest 16 ahead and 12 behind stays in memory on wifi, and of
  5 on other networks. On wifi videos beyond that keep theirs too, up to 40 MB together. 50 places on each side
  are remembered with their position.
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

The unit tests are in `PlaybackQueue*Tests`, `ClipTypeTests`, `ServerRaceTests`, `RecoveryTests`, `HomeFeedTests`, `ListFeedTests` and
`RowPreparerTests`. They use real
players and a small local server that can be slow, silent or cut off.
