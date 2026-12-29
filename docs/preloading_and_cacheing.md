# Preloading and Caching

Every feed (Home, Search, Favorites, Similar) has one `PlaybackQueue`. It owns the videos, their players and their
order. Nothing else creates a player for a feed, and everything on screen about loading is read from it.

This is about videos that AVPlayer loads from their address, which is most of them. What is
different for a video that is played from the byte store is in [playback_methods.md](playback_methods.md).

The rules it follows:

- A swipe is never refused, in either direction, except at the end of a list.
- A slow video keeps its place and keeps loading. Only a video that is proven unplayable, or one that
  this build has no way to play yet, is passed over. See "When the queue stops trying".
- "Ready" has one meaning everywhere: the swipe, the coloured edge, the buffer display and the log. The edge and the
  display also count a primed video, see below, and the log marks it with `primed=true`.

## The parts

| File | What it does |
| --- | --- |
| `PlaybackQueue` | What views see, moving, pausing, recovery, the clock |
| `PlaybackQueue+Planning` | Which videos come next, and which of them load |
| `PlaybackQueue+Places` | The same video more than once: what its slots share, and where each one starts |
| `PlaybackQueue+Loading` | Lookup, player, retries, deadlines |
| `PlaybackQueue+Verdicts`, `Proof`, `Need` | When the queue stops trying to play a video, and what that takes |
| `PlaybackQueue+Damage` | Damage in a film that plays, and a device that decodes nothing for a while |
| `PlaybackQueue+Films` | What a slot does differently when its video comes from the byte store |
| `FilmSession`, `FilmSessions` | One film for everybody who shows it, see [playback_methods.md](playback_methods.md) |
| `PlaybackQueue+PuttingBack` | Home: a video with lasting trouble goes back to the feed and comes again later |
| `ItemInspector`, `ControlRecord` | Ask the servers whether a video is gone, and remember whether they served others |
| `QueueSlot` | One place in the feed: its video, player, state and playing position |
| `FeedSource` | Where entries come from. `RandomFeedSource` for Home, `ListFeedSource` for the lists |
| `VideoResolver` | From identifier to playable video: file choice, addresses, start position |
| `StartPlaces` | Chooses where a video starts, apart from its last few starts |
| `SlotReadiness` | The one rule for "ready" |
| `PlayerItemObserver` | Watches one player item, and looks for its first picture |
| `PlaybackQueue+Slimming`, `SlimCopy` | Small copies in place of videos that hold a lot |
| `MemoryBudget`, `MemoryLedger` | How much the videos may hold, and who else needs memory |
| `ServerRecord` | Which servers were faster lately |
| `PlaybackQueue+Race`, `RivalLoad` | A second source for a load that is late |
| `RowPreparer`, `RowLoad`, `AssetPrimer` | Look up and prime the videos of the list rows on screen, before one is tapped |
| `PlaybackQueue+RowLoad` | Goes on with what the tapped row was loading |
| `VideoPicture` | The first picture of a video as a small JPEG, shown while it has no player |
| `PictureShapes` | Where the picture is in a file with black bars, see [black_bars.md](black_bars.md) |
| `ConnectivityMonitor` | Network conditions as a stream, so tests can supply their own |
| `QueueFeedViewModel` | Connects a queue to the app. Subclasses: `VideoPlayerViewModel`, `ListFeedViewModel` |
| `QueuePagerView` | The pages and the swipe gesture |

## Life of a slot

`idle` → `resolving` (metadata lookup) → `buffering` (has a player) → `ready`

A slot further away is **primed** instead: a player loads about 5 seconds of video, then it is released and the asset
kept. The slot is `idle` again with `isPrimed` set. The next player on that asset starts at exactly the same place
(`primedTime`) and is ready in a few tenths of a second without the server. Starting at another keyframe nearby, or with
less than about 5 seconds, it has to wait for the server again.

A film from the byte store first loads without a player, until it is open. It is ready by what the store holds, not by what the
player says. An indexed film is primed without a player at all, see [playback_methods.md](playback_methods.md).

A random start is usually seconds after a keyframe, and the player goes back to that. It then leaves out what lies between the first 64 kB
behind the keyframe and the random place, and loads the rest of the file, up to 33 MB. The observer notices bytes that do not count as loaded
and seeks to the same place once more, which closes the gap (`loadGap()`, `EVT gap_loaded`). Only while the video loads off screen.

A primed slot also keeps the picture it will start with (`picture`), or the one where the user left it. Its page shows that
instead of the small blurred still, so nobody sees whether a page has a player. The picture is also measured for black bars, which
gives the slot its `crop`, see [black_bars.md](black_bars.md).

- `waiting`: every source failed, and another round follows.
- `unavailable(Proof)`: proven unplayable, for example removed from the Archive. Home drops it. A list shows a message.
- `setAside(Need)`: the file is there, but this build has no way to play it. Not a proof. Home and lists treat it the same.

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
other copies, and otherwise sets the video aside (`noPicture`). [clip_types.md](clip_types.md) lists the kinds of files that
need special care.

## What is loaded

| | Wifi | Expensive, such as cellular | Low Data Mode |
| --- | --- | --- | --- |
| Loaded in the direction of travel | 3 | 2 | 1 |
| Loaded on the other side | 2 | 2 | 2 |
| Primed up to this place, direction of travel / other side | 12 (4 more while flicking, and 4 more with memory to spare) / 8 | 8 (4 more while flicking), but 4 once 40 MB are waiting there / 4 | none |
| Loads at a time | 5 | 4 | 1 |
| Next and previous give their players up | with little memory: 10 seconds after the last swipe or touch, when they hold more than 16 MB. With memory to spare: never | 2 seconds after the last swipe or touch | once they are ready |
| List rows primed | 8, 6 at a time | none | none |

- A load takes 2 to 6 seconds and a quick swipe half a second, so quick flicks live on the primed stock. Priming begins when
  the first video plays.
- At launch the first video that is ready is shown, so the first five all take part.
- Archive.org often gives each connection only 0.2 MB a second, so after 2 seconds a load makes room for another one. On
  cellular it is only one while the video on screen is still loading.
- After 6 seconds of loading a video is slow. Others load beyond it, and it goes on loading next to them. In Home, a
  video that is ready or primed may move in front of a slow one, unless a finger is on the screen.
- A small preset, and a list that is shorter than the stock, come round, so one video is in the queue several times. See below.
- 50 places on each side are remembered with their position.

### The same video more than once

Every place in the queue starts where its own lookup says, and that is a new random place each time. Only the place that the user
swipes back to goes on where it was left. `shareData()` used to hand the place on together with the data, so from the third time on a
preset with one video always started at the same moment (#222).

- **Different starts** load their own first seconds, each into an asset of its own, like different videos. That costs as much data as
  a feed of different videos does, and the same limits apply. One asset for all would never forget anything and grow with every swipe.
- **The same start** is loaded once: a favorite, a short video, "Start Videos at Beginning". The others use the data from where it
  began (`loadedFrom`), not from where the user left it. One that was watched and holds more than 16 MB is not shared,
  so from then on the next round loads for itself, also while that one is still on screen.
- **A large index** (`largeIndex`, from about 3 hours of film) is shared also when the starts differ, because it is larger than all
  the rest. No more than 4 slots use one asset (`mostPlaces`), and the next ones on the way get it first. `AssetShare` knows its bytes: every player reports what the whole
  asset has downloaded, also through other players, but a slot without one knows only what was there until it lost its player.
- **A film from the byte store** has one session for all places. They are prepared one after the other, so that the video on screen
  never waits for more than one of them. They also share the memory for its pieces, 12 or 16 MB, which is often less than the stock
  needs, so a primed place may have lost its pieces. That is no harm: its bytes are on disk, and the pieces are made again when a slot
  nearby gets its player. Keeping the pieces of the next places, and making lost ones again early, was tried for #222 and left out:
  it was a lot of code, and swipes in the app were no faster with it.

**Random, but not the same again.** Playing begins at a keyframe, and archive films have one every 3 to 10 seconds. So in a video of a
minute one start in five looked like the one before. `StartPlaces` keeps a new start away from the last three of the same video: by a
quarter of the possible places from the last one, but no more than 15 seconds. Among all others every place is equally likely.

**Faster than loading.** With one video everything comes from one file, and a slow server holds up every load. When a swipe follows the
one before within 3 seconds (`borrowsWithin`) and the next slot has nothing loaded, it starts from a place of the same video that is
loaded (`borrowPlace()`, `EVT place_borrowed`): the one that was shown longest ago, and the one just shown only if there is no other.
Whoever watches for longer always gets a new place, also when that has to load. A favorite or a video that begins at 0 borrows only the
data from its own start, never the place where it was left.
Measured with one indexed film from archive.org and a swipe a second, in four pairs of runs of 33 landings: without borrowing 0, 2, 8 and
23 of them never showed a moving picture before the next swipe (the Mac was busy during the last two), with it none in any run. In a later series of 7 runs
it was 1 of 217: that slot was primed and had a player, whose item took 1.3 seconds longer to open, and a primed slot does not borrow. Why it
took so long is not known. How often any of this happens depends on the server.

### Who may keep a player

A paused player goes on downloading, up to about 33 MB for each asset. `preferredForwardBufferDuration`,
`forwardPlaybackEndTime` and `cancelLoading()` make no difference for these files. Only letting go of the player stops it.

- There are never more than 10 players (`mostPlayers`), because each may take a decoder. Neighbours go first, and loads
  further away wait.
- A neighbour with more than 16 MB (`fullBytes`) rests: it gives its player up and is primed. On wifi, next and previous keep
  theirs until nobody has swiped or touched the video for 10 seconds (`settledAfter`), and for good while there is memory to
  spare (`isRoomy`): getting a player back takes a few tenths of a second, and the swipe after a minute on one video waited
  for exactly that.
- A player that waits loses its decoded first pictures: after a minute, a ready neighbour took 450 to 950 ms to start, not
  150. So next and previous decode them again every 20 seconds (`prerollAge`) and when a finger comes down
  (`refreshPreroll`). It needs no data from the server.
- While the user flicks, of the videos further away than next and previous none gets a new player. It would have half a second,
  and take the connection and the memory from the primed stock. Those that have one keep it, unless all
  10 places are taken and a video waits for one: then videos far away that have loaded enough give theirs up (`freePlace()`).
  The usual ones get theirs 2 seconds after the last flick.
- Where data costs money, every neighbour rests once it is primed, and next and previous after the dwell. When a finger
  touches the video they get their players back at once, so they are about ready when it lets go. A feed that is not on screen
  does not wait for the dwell. What was still loading finishes its first seconds and rests too.
- No neighbour rests while the video on screen cannot be played. In Home only a ready video takes its place.

### Small copies

An asset never forgets what it has downloaded. A video that was watched for half a minute holds 30 MB, and coming back to it
takes about 5. Such videos used to fill the memory, and the primed stock was dropped, then loaded again 3 seconds before a flick
needed it.

So a watched video with more than 16 MB is loaded once more, from the place where the user left it, and the new asset takes
the place of the old one (`slim()`, `EVT slot_slimmed`). The old one stays until then, so the video is ready all the time. This
costs about 5 MB of data, happens only on wifi, one video at a time, when nobody has swiped or touched for 3 seconds
and little else is loading. Next and previous wait for the 10 seconds. A video whose index alone is large is left as it is. A
small copy has no player until the user comes near or touches the video.

### What waits until a swipe is over

A landing has about one frame. Whatever is not needed for it waits, because it froze the pages for up to 140 ms:

- AVKit's controls go to the new page once the pages are at rest, and pages further away are built after that.
- The forward buffer. Setting it makes the main thread wait for a player that has just started or stopped. The video on
  screen gets its own 0.6 s after the last swipe, and the one that was left 0.5 s later, also while swiping goes on.
- Never ask a player for its time or loaded ranges in a view that is drawn during a swipe.

### Memory

- What all videos may hold together follows the memory of the device and of the app (`MemoryBudget`, see below): 48 to
  320 MB. What an asset holds is about what it has downloaded. The ones
  with a player go first, then the nearest. Beyond the two nearest of each side, two in the direction of travel come before each
  one on the other side. One that is dropped keeps its place, details and position. A quarter
  more is allowed before something is dropped, so that nothing is loaded and dropped in turns.
- What a video is expected to take when it loads again is what its first seconds took (`knownBytes`), not what it grew to.
- While a list plays, Home keeps one player, and the data of the next and previous videos only when it is little (`rest()`).
  After a few seconds a small copy takes the place of the current video too, and then there is no player left.
  These three are loaded again as soon as the list's player closes (`prepareReturn()`), the others when Home is back on screen.
- Both kinds of memory limits also count while the queue is paused, for example behind the trim screen. Then only the current
  video keeps its player, and next and previous their data.
- The app acts as after a memory warning when it uses more than 30% of the device's memory or 60% of what the system allows
  it, or when less than 15% of that (at least 200 MB) are left.
- After a memory warning only the nearest videos stay loaded. The usual number of players comes back after a quiet
  minute, and the data of videos without a player after another one.
- When the device runs out of decoders (`noResources`), only one video on each side keeps a player for half a minute, and
  the video that failed is tried again. `decodeFailed` can mean the same, so it counts against a video only when it
  happens again with that much room.

`PlaybackQueue.Configuration` holds these numbers and all deadlines.

The budget and the limits above count the data of direct videos. Of a film they count the pieces that its session holds in memory, once
for all slots that show it. The byte store counts for itself, with at most a quarter of the budget.

### How much the videos may hold

iOS has no fixed limit for an app. It tells an app how much it may still take (`os_proc_available_memory`), and stops the app
that uses most when the device runs short. So `MemoryBudget` is a rule without state, checked every second:

- The whole app aims at 15% of the device's memory, and at no more than 35% of what the system allows it.
- From that comes off what the app uses besides the videos, which is measured: its memory less what the queues and the list
  rows count as theirs (`MemoryLedger`). At least 250 MB are assumed, so that a launch does not load what has to go a minute
  later. When anything else in the app grows, the videos get less at once, long before the system warns. What a feed has just
  let go of counts as held for 5 more seconds, because the memory comes back a moment after the count.
- The queue lets its videos hold up to a quarter more than it plans with, so the rest is divided by 1.25.
- The result is between 48 and 320 MB, in steps of 8. It falls at once and rises by 8 MB a second.
- So at 320 MB they really hold up to 400 MB, and the whole app takes 600 to 690 MB in the simulator. With the fixed 165 MB of
  before it was 400 to 440 MB. What that buys: after 25 seconds of rest and 45 quick flicks ahead, 1 landing found a video that was
  still loading. With 160 and with 136 MB it was 10 and 11. Fewer videos are loaded a second time, too: about 5 in 240 swipes
  both ways, not 20.
- Over a long run the memory levels off: 450 to 490 MB at five equal rests in 355 swipes. Players, items and films are freed. One
  thing is not: every `AVPlayerViewController` that has shown its controls leaves AVKit's volume control behind, 20 views and
  about 0.1 MB (seen on iOS 27.2, also without any code of this app). Taking away its interactions, gestures, targets or
  animations does not help, and using one controller again takes more memory than it saves.
- With 230 MB or more there is "room to spare": next and previous keep their players, and four more videos are primed ahead.
  It ends below 198 MB, so that it does not come and go with the memory that those players take. For each queue this is measured by its
  own share: a list beside a Home that holds 100 MB may have no room although the app has.

| Device | Videos may hold |
| --- | --- |
| 3 GB (iPhone SE, 2nd generation) | about 160 MB, as before |
| 4 GB | about 280 MB, all feeds together |
| 6 GB and more | 320 MB |
| Simulator | 320 MB. `SIMULATED_MEMORY_GB=3` in the environment of a Debug build makes it plan as a small phone |

One budget serves all queues: the feed on screen gets it less what the others hold, such as Home while it waits behind a list,
and the rows of a list.

**Somebody who needs memory for a while**, such as a converter for an old format, says so before it takes it:

```swift
let reservation = MemoryLedger.shared.reserve(180_000_000, for: "converter")
// ... lower `reservation.bytes` as the memory is really taken: from then on it shows in the app's memory
reservation.release()
```

The queues let go at once, the videos furthest from the one on screen first. Players and the nearest stock stay. When there is no room
even so, the video that needed it ends as `setAside(.memory)`. It is examined again when the user lands on it, and when the app or
the network returns, not by itself when the memory is free again.

In a Debug build started with `MEMORY_MAP=1`, the log says every 3 seconds where the app's memory is, by kind of region and by
malloc zone (`EVT memory_map`, see `MemoryMap`). Tools that attach to the process cannot be used on an unattended Mac.

## Addresses and retries

Most items are on two servers, their own and one with a copy (`alternate_locations`). A video streams from the group of
servers that was faster in the last minutes, then from the other. A load that takes twice as long as usual, and at least 3
seconds, gets a rival from the other server. The first that can play is used. [clip_types.md](clip_types.md) has the numbers
and limits. The permanent `archive.org/download/` address is the last one for each file, because its redirects are slow,
and the only one that is ever stored (favorites).

List rows are primed with limits of their own (`AssetPrimer.Patience`): loading ends after 8 seconds without data, after 3
seconds with everything but a picture, when the row leaves the screen, and when the network becomes a metered one. A slow row
goes on without keeping others waiting. One that was cut short, for example by a player that opened, is finished later.

A row can be tapped at any moment, so (`RowPreparer`, `RowLoad`):

- All rows of a screen load at the same time. The servers give each connection a set speed, and three at a time meant that the row in the
  middle of the screen waited for the ones above it. It begins 0.2 seconds after a row has appeared, also while the list still moves.
- Rows that leave the screen stop loading at once and keep nobody waiting. The next 6 rows below it are looked up, which is one small
  request each.
- When a row has not opened its file after 1 second or loaded its first seconds after 2, or its server fails, the other server that holds
  the file is asked too. At most three rows do that at a time.
- Rows that have left the screen keep their first seconds only as long as no more than 8 rows have them.
- When the player closes, the videos it had loaded and nobody watched go back to their rows (`takeBack`), so that the next tap is as quick.
- **After a tap the queue takes the players of the row as they are** (`takeOver`, `EVT row_taken`), also both when two servers were asked, and
  the other rows stop. Until then it let go of the player and began again, with a new connection, seek and first picture.
- After a 429 or a block (`ArchiveThrottle`) only two rows load at a time, no other server is asked, and nothing is looked up ahead.

A server that hangs is left for the other one at once. In other cases the queue first looks the item up again. When every
source has failed, it waits and starts another round, from the beginning of the video if it never showed a picture. Position
and place are kept otherwise. Long videos get more time to open, because their index is large, and arriving bytes count as
progress even when nothing can be played yet.

### When the queue stops trying

Never because of a number of attempts, a time limit, an error of the player or trouble with a server. A failed video waits 1, 2, 4,
8, 15, 30, then 60 seconds, for as long as it is in the queue; at most 4 seconds on screen when the network or a server is the reason.
`PlaybackFailure.subject` says what a failure is about, and so what comes next.

A `Proof` can only be made by the functions in `Proof.swift`, from evidence:

| Proof | Evidence |
| --- | --- |
| `takenDown` | `is_dark` in the metadata. Or two answers without a list of files, 30 seconds apart, while the service answered properly about another item in between. When no other lookup shows that, the queue asks about a random item. |
| `noVideoInItem`, `everyVideoPrivate` | One complete list of files. Whatever could be a video leaves the question open. |
| `goneEverywhere` | Every address of every copy answers 404 or 410 to a request for one byte, twice, 30 seconds apart, with fresh metadata in between. For 401 and 403 the server at the end of the redirects must also have served another item in between, see below. |

Whether a server that refuses one item serves another is hardly ever seen by chance, so after a refusal the queue asks it for one byte
of another item it knows there (`askForAnother`). The Archive has hundreds of servers, and of most of them the app knows no other item.
Then the permanent address of any other item has to lead to its file.

A client that is blocked is refused everything. After refusals for more than three items within a minute
(`ArchiveThrottle.isBlocked`), nothing of the second kind counts.

A video is set aside when every copy arrived and none showed a picture (4:4:4 colours, for example), or when an item holds
only kinds of video that are not offered yet. It is not loaded again before the app restarts, because that would cost
megabytes and end the same; "Try Again" on the error screen does examine it again. What it had downloaded is let go at
once, also in a list, where it keeps its place: up to 30 MB that nobody can watch would come off what the other videos may
hold. A file that the player does not recognise is first checked with the byte store, because a page about some trouble in
its place looks the same. A copy that has once shown its picture is never the
reason to set a video aside, and what another copy does says nothing about it. The one exception: the same copy later shows no picture at all.

**The device may be the reason.** `decodeFailed` and `noPicture` count only when another video has shown its picture since the load began, or
since the last such failure. Until then a video with a decoder error waits and tries again at its place. One without an error and without
a picture is set aside, but examined again as soon as another video shows a picture, when the app or the network returns, and when the user
lands on it.

**Damage in the middle of a film.** The other servers and the other copies are asked for the same place. When none can show it, the film goes
on 5 seconds later, then 15, 45 and so on until it plays (`EVT damage_passed`). It never goes back to its beginning for that, where it would only
play up to the same damage again. When nothing is left behind the damage, it starts again like every video after its end.

Proofs from servers are forgotten when the app returns or the network does. Those from metadata and set-aside videos stay for the
session. Home does not offer what is in `unplayable`, not even when nothing else is left. While a video has trouble, other places in the
queue with the same video wait for it.

The player reports status 403 as a file of no known kind too (iOS 27), so the servers are asked in that case as well. Before the next
source, the old asset is told to stop (`cancelLoading()`): its requests otherwise went on for a minute without a player, and after 31 of
them in a row the main thread stood still for almost four minutes.

When five videos in a row are passed over, Home waits up to 4 seconds before it plans more. Meanwhile there is one page to swipe to when nothing
else is left. It is looked up when the wait ends, or at once when the user lands on it.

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
  Home queue, or the queue of the list player while that is open. It is always there, also while a tap has hidden the player's UI.
- Until there is a first video, a full-screen animation hides everything (`LoadingCover`). It opens when the current video is ready
  and its page has reported a picture (`QueueSlot.isOnDisplay`), or a second after it is ready when no picture comes. Errors are
  shown at once. For a video opened from a list, it comes after 0.4 s, and after 20 s more the player says what it is waiting for.
  A swipe to a video that is not ready shows the still picture and a small spinner instead.
- The buffer display (Settings, "Show Buffer Indicators") shows previous, current and next. Yellow and green mean
  ready. Orange and red mean loading.

## Checking it

`SwipeMetrics` logs lines that start with `EVT` in the `metrics` category: `landed`, `playing`, `watched`, `ready`, `slot_slow`,
`slot_retry`, `slot_failed` (proven), `set_aside`, `slot_inspected`, `damage_passed`, `gap_loaded`, `deferred`, `redrawn`, `slot_slimmed`, `slot_nudged`, `queue_rest`, `rows_rest`, `rival_start`, `rival_end` and
others. `scripts/swipetest.py` drives the app in the simulator and summarises them:

```bash
scripts/swipetest.py build
scripts/swipetest.py run --feed home --plan "n*30 p*10" --mode pace --every 2
```

A landing is two lines with the same `landing` number. `landed` says what the user found: `kind` and `method` (the kind of file, and
how its bytes reach the player), and `prepared`, which is true for a video that was ready or primed. `watched` comes when the user has
left, or 15 seconds after the video began to move: `moving_ms`, and how often and how long it stood still again (`stalls`,
`stalled_ms`, see `LandingWatch`). A pause is no stall.

### Comparing two builds (gate F)

Random videos from live servers cannot show whether a build has become slower. With `--fixed` a Debug build plays a fixed list of
generated videos in a fixed order, from a server on the Mac with set delays and speeds (`FixedFeed`, `scripts/fixedfeed.py`):

```bash
scripts/swipetest.py run --fixed --app OLD/LATV.app --out old1     # in turn with the new one, twice each
scripts/swipetest.py run --fixed --app NEW/LATV.app --out new1
scripts/swipetest.py gate old1,old2 new1,new2
```

One run is 240 swipes both ways, one every 0.6 seconds, and takes about four minutes. The new build passes when its median time from
the finger to the moving video is at most 10% and the 95th percentile at most 20% above the old one's, and
when at most 2% more videos did not move before the next swipe. Do nothing else on the Mac
meanwhile.

### Films from the byte store (gate G1)

`--kinds` plays another fixed list, of films that direct playback is slow with, in quick runs. `g1` judges the landings on films that
were prepared: a median of at most 200 ms and a 95th percentile of at most 430 ms, for at least 200 landings.

```bash
scripts/swipetest.py run --fixed --kinds soundApart,largeIndex,heavy,ordinary --methods direct,indexed --indexed soundApart,largeIndex,heavy --out a
scripts/swipetest.py g1 a,b
```

`slot_primed` says `why=stored` for a film that was primed without a player. `slot_starved` tells how long a film waited for bytes before it
got a new item, `slot_rerouted` that a look into the file changed the way, and `rival_start` has the `method` of the second load.

`--network cellular` and `--network low` make a Debug build believe that it is on such a network.

The unit tests are in `PlaybackQueue*Tests`, `PrimingTests`, `SlimmingTests`, `ClipTypeTests`, `ServerRaceTests`, `EndStateTests`, `DamageTests`, `MemoryBudgetTests`, `RecoveryTests`, `HomeFeedTests`, `ListFeedTests` and
`RowPreparerTests`. They use real
players and a small local server that can be slow, silent or cut off.
