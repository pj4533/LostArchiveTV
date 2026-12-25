# Trimming

The crop button (`TrimButton`) saves a part of the current video to Photos. It works the same in every feed.

## The steps

`VideoInfoOverlay` keeps the step in `trimStep` and shows one sheet for all of them.

1. **Pause.** The feed is paused with `setPaused(true, reason: .trim)` as long as `trimStep` is not `.none`. Nothing else can start the video or use the connection meanwhile.
2. **Download.** `TrimDownloadView` shows the progress of `TrimDownloadViewModel`, which downloads the whole file that is playing. It offers another try after an error. Cancelling deletes what was downloaded.
3. **Select.** `VideoTrimView` and `VideoTrimViewModel` open the local file in a player of their own. The selection starts where the user was watching and is a minute long, or less near the end of a video.
4. **Save.** `VideoExportService` asks for permission to add to Photos, then `VideoTrimManager` exports the selection and `PhotoLibrary` saves it. After an error the selection is still there.
5. **Close.** However the sheet was closed, `prepareForDismissal()` stops the player and deletes the download. The feed goes on.

## The parts

| Part | What it does |
| --- | --- |
| `VideoTrimViewModel` | Opening, saving, closing |
| `VideoTrimViewModel+PlaybackControl` | Plays the selection |
| `VideoTrimViewModel+HandleDragging` | Moves the handles |
| `VideoTrimViewModel+Thumbnails` | Pictures for the timeline |
| `TimelineManager` | Converts between time and position, and keeps the selection valid |
| `TimelineView`, `TrimHandle` | The timeline on screen. VoiceOver can move the handles too |
| `TrimmedVideoFile` | Names of the temporary files. Deletes leftovers of earlier runs at launch |
| `BackgroundTime` | Asks iOS for time to finish a download or a save after the app was closed |

## Tests

`TrimDownloadTests`, `VideoTrimViewModelTests`, `TimelineManagerTests`, `TrimmedVideoFileTests`, and the trim tests in `HomeFeedTests` and `RecoveryTests`.
