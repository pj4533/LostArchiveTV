# Trimming

The crop button (`TrimButton`) saves a part of the current video to Photos. It works the same in every feed.

## The steps

`VideoInfoOverlay` keeps the step in `trimStep` and shows one sheet for all of them.

1. **Pause.** The feed is paused with `setPaused(true, reason: .trim)` as long as `trimStep` is not `.none`. Nothing else can start the video or use the connection meanwhile.
2. **Download.** `TrimDownloadView` shows the progress of `TrimDownloadViewModel`, which downloads the whole file that is playing. It offers another try after an error. Cancelling deletes what was downloaded.
   A film that only plays in pieces has no file that AVFoundation could open. For it, `ClipFile.write` puts the pieces around the playhead together to a plain MP4 file, see below.
3. **Select.** `VideoTrimView` and `VideoTrimViewModel` open the local file in a player of their own. The selection starts where the user was watching and is a minute long, or less near the end of a video. See "The strip" below.
4. **Save.** `VideoExportService` asks for permission to add to Photos, then `VideoTrimManager` exports the selection and `PhotoLibrary` saves it. After an error the selection is still there.
5. **Close.** However the sheet was closed, `prepareForDismissal()` stops the player and deletes the download. The feed goes on.

## The strip

The strip works like the one in Apple's Photos, with more zoom, because videos here last up to several hours (issue #211).

**The selection is two times. What the strip shows is another thing** (`TimelineViewport`). Zooming, scrolling and holding change only what is shown, so they cannot move a handle. `TrimTimeline` is the one owner of both, of the playhead and of what the fingers do. It is a plain value that only calculates: it takes places and times, and returns what has to happen (pause, show a picture, animate, haptics). Its numbers are together in `TrimTimeline.Numbers`.

- **One finger moves things**: a handle, or the playhead when it is on the film. Until it has moved a little or rested, nothing changes, because it may be the first of two. A handle keeps the place under the finger that it was taken at: what the finger went before the drag began is caught up in a tenth of a second.
- **Two fingers move the view**: pinching zooms, moving both scrolls. One of the two may be above or below the strip. Which of the two it is, is decided when the second finger lands (`secondFinger`), because UIKit recognises a pinch only when the fingers move. If the first one has not moved, however long it has rested and even if it has zoomed in, it waits, and the pinch begins from what is visible. A drag that is clearly meant goes on: one that is older than 0.3 seconds, or a correction after a zoom.
- **Holding still** for half a second on something zooms in five times around it. After another movement and another rest it zooms again, down to 60 points a second, which is half a frame a point. A handle that is held again without moving goes straight to the zoom it had last. Letting go returns to the view from before.
- **At the edges** of the strip a finger makes it scroll. After a rest the first 24 points are a correction and never scroll, wherever the handle stands and whether or not there was a closer view to zoom to. If the strip ends before that, the view comes along point by point. What is dragged never leaves the view: when it has reached its limit, the strip stops too.
- **Handles** stand outside the selection, so they never lie on each other. One whose time is out of view waits at the edge, darker. A tap on it goes there, a drag brings it.
- **A touch that begins on the strip is the strip's**, also right beside a button: buttons take touches from up to 17 points outside, so they have to wait for the recogniser of the strip to fail. When the strip changes its width, as when the phone is turned, a finger that is down is let go, and what it chose stays.
- **It opens** with three times the selection. The button with the magnifying glass goes to the whole video and back. The thin line under the strip says where the visible part and the selection are in the video.
- **Times** have as many digits as the zoom allows to choose, and a dragged handle takes round ones.
- **Play** begins three seconds before the end when the end was moved last, else at the playhead. The strip turns a page when the playhead runs out of view, but not when the user has scrolled away from it.
- **VoiceOver** has the start, the playhead and the end as adjustable elements of a second each, with actions for other steps and "Move to Playhead". When the playhead is on the other side of the other handle, that one goes along and the clip keeps its length.

**The gestures are UIKit recognisers** (`TrimStripGestures`). With SwiftUI's own a pinch fails when its fingers land a few hundredths of a second apart. All three have to be on the same view: with the touch on the strip and the others on the screen around it, a pinch with one finger on the video was not recognised. That is also why the tap on the video is one of UIKit.

**Pictures of the strip** (`FilmStripTiles`, `FilmStripCache`) stand at fixed times, each for a power of two seconds, so that they are used again after zooming. Up to 48 for the whole video are always there. Closer ones are made once the view has been still for 0.1 seconds, and at most 160 are kept. One that fails is not asked for again, until the app comes back from the background.

**The picture of the video** follows through `FrameSeeker`: one seek at a time, and only to the newest place. When a point is longer than half a second it takes any picture nearby while the finger moves, which is many times quicker, and the exact one when it rests.

To see it in the simulator, start `scripts/fixedfeed.py serve` and launch a Debug build with `-FixedFeed` and the address. The trim download comes from that server too.

## Films in pieces

`BaseVideoViewModel.currentClipSource` says what the trim screen gets: `.file` with an address, or `.film` with a `FilmClip`.

- **Part**: the whole film up to ten minutes, else ten minutes around the playhead. It begins and ends where pieces do. This is the only place where trimming differs between videos: the timeline ends with the part. `ClipFile.seconds` says which part of the film it is, and `TrimStart.inside` moves the playhead into it.
- **Times**: pieces are ten seconds later than the film (`FragmentWriter.base`). `ClipTrack` writes all times anew, so the file begins at 0 with a picture. Pictures that are only needed for decoding, and sound from before the first picture, are in the file but hidden by its edit list.
- **Room**: twice the expected size must be free, for the file and for the saved clip. That is checked before anything is loaded.
- **Leaving the app**: `BackgroundTime` gives some seconds. `FilmClip.hold` keeps the film and the byte store open meanwhile. When iOS stops the app all the same, writing goes on after the return: the store waits, it does not fail.
- **A new kind of film** in pieces needs `ClipPieces`, five short functions.

## The parts

| Part | What it does |
| --- | --- |
| `VideoTrimViewModel` | Opening, saving, closing |
| `VideoTrimViewModel+PlaybackControl` | Plays the selection |
| `VideoTrimViewModel+Timeline` | Passes fingers and VoiceOver to the timeline, and does what it asks for |
| `ClipFile`, `ClipWriter`, `ClipTrack` | Write a part of a film in pieces to a plain file |
| `ClipPieces`, `FragmentReader` | Where the pieces come from, and what is in them |
| `TrimTimeline`, `TrimTimeline+Touch`, `TrimTimeline+TwoFingers` | The selection, the playhead, the view, and the fingers |
| `TimelineViewport`, `TrimLayout`, `TrimTimeFormat` | What is visible, where things are drawn and what a finger takes, and the times as text |
| `FilmStripTiles`, `FilmStripCache` | Pictures of the strip |
| `FrameSeeker` | Lets the picture of the video follow a finger |
| `TrimTimelineView`, `TrimStrip`, `TrimStripGestures`, `TrimOverviewLine`, `TrimInfoRow`, `TrimVideoView` | The screen, put together in `VideoTrimView` |
| `TrimmedVideoFile` | Names of the temporary files. Deletes leftovers of earlier runs at launch |
| `BackgroundTime` | Asks iOS for time to finish a download or a save after the app was closed |

## Tests

`TrimDownloadTests`, `StoredTrimTests`, `ClipFileTests`, `VideoTrimViewModelTests`, `TrimTimelineTests`, `TimelineViewportTests`, `TrimTimeFormatTests`, `TrimInfoRowTests`, `FilmStripTests`, `FrameSeekerTests`, `TrimmedVideoFileTests`, and the trim tests in `HomeFeedTests` and `RecoveryTests`.
