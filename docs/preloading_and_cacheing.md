# Preloading and Caching

Every feed (Home, Search, Favorites, Similar) has one `PlaybackQueue`. It owns the videos, their players and their
order. Nothing else creates a player for a feed, and everything on screen about loading is read from it.

The rules it follows:

- A swipe is never refused, in either direction, except at the end of a list.
- A slow video keeps its place and keeps loading. Only a video that is proven unplayable is passed over.
- "Ready" has one meaning everywhere: the swipe, the coloured edge, the buffer display and the log.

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
| `PlayerItemObserver` | Watches one player item |
| `RowPreparer` | Looks up and opens the videos of the list rows on screen, before one is tapped |
| `ConnectivityMonitor` | Network conditions as a stream, so tests can supply their own |
| `QueueFeedViewModel` | Connects a queue to the app. Subclasses: `VideoPlayerViewModel`, `ListFeedViewModel` |
| `QueuePagerView` | The pages and the swipe gesture |

## Life of a slot

`idle` → `resolving` (metadata lookup) → `buffering` (has a player) → `ready`

- `waiting`: every source failed, and another round follows.
- `unavailable`: proven unplayable, for example removed from the Archive. Home drops it. A list shows a message.

A slot is ready when its item can play, it is at its start position, at least 3 seconds are loaded (or AVPlayer says
it will keep up), and the first pictures are decoded. A player decodes only while it is part of a page, so the first
pages exist under the loading screen, before any video is current.

AVPlayer reports no error for a file whose picture it cannot decode: the clock runs over a black screen. The queue
checks the tracks of every opened video, tries other copies of it, and otherwise calls it unavailable (`noPicture`).

## What is loaded

- 3 videos in the direction of travel, 2 on expensive networks such as cellular, 1 in Low Data Mode. 2 on the other side.
- Three neighbours fill their first buffer at a time. On a metered network it is two, or one while the video on screen
  is still loading.
- Connecting and reading the index take most of the time. So the 2 videos after those (1 on cellular, none in Low Data
  Mode) have their files opened without a player, which costs about 1 MB each.
- The rows of a list on screen are looked up and opened too, three at a time, except on metered networks.
- After 6 seconds of loading a video is slow. Others load beyond it, and it goes on loading next to them. In Home, a
  video that is ready may move in front of a slow one, unless a finger is on the screen.
- Players further away are released. Data of the nearest 5 on each side stays in memory, and 50 places on each side
  are remembered with their position.
- After a memory warning only the nearest videos stay loaded. The usual number of players comes back after a quiet
  minute, and the data of videos without a player after another one.

`PlaybackQueue.Configuration` holds these numbers and all deadlines.

## Addresses and retries

A video streams from the item's own server when the metadata names one. Next comes the server with a copy of the item
(`alternate_locations`). The permanent `archive.org/download/` address is the last one for each file, because its
redirects are slow, and the only one that is ever stored (favorites). A server that hangs is left for the other one at
once. In other cases the queue first looks the item up again. When every source has failed, it waits and starts another
round. Position and place are kept. Videos longer than an hour get more time to open, because their index is large.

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
`slot_retry`, `slot_failed` and others. `scripts/swipetest.py` drives the app in the simulator and summarises them:

```bash
scripts/swipetest.py build
scripts/swipetest.py run --feed home --plan "n*30 p*10" --mode pace --every 2
```

The unit tests are in `PlaybackQueue*Tests`, `RecoveryTests`, `HomeFeedTests`, `ListFeedTests` and
`RowPreparerTests`. They use real
players and a small local server that can be slow, silent or cut off.
