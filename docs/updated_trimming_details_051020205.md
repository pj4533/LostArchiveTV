# Trimming

The crop button (`TrimButton`) saves a part of the current video to Photos. It works the same in every feed.

## The steps

`VideoInfoOverlay` keeps the step in `trimStep` and shows one sheet for all of them.

1. **Pause.** The feed is paused with `setPaused(true, reason: .trim)` as long as `trimStep` is not `.none`. Nothing else can start the video or use the connection meanwhile.
2. **Download.** `TrimDownloadView` shows the progress of `TrimDownloadViewModel`, which downloads the whole file that is playing. It offers another try after an error. Cancelling deletes what was downloaded.
   A film that only plays in pieces has no file that AVFoundation could open. For it, `ClipFile.write` puts the pieces around the playhead together to a plain MP4 file, see below.
3. **Select.** `VideoTrimView` and `VideoTrimViewModel` open the local file in a player of their own. The selection starts where the user was watching and is a minute long, or less near the end of a video.
4. **Save.** `VideoExportService` asks for permission to add to Photos, then `VideoTrimManager` exports the selection and `PhotoLibrary` saves it. After an error the selection is still there.
5. **Close.** However the sheet was closed, `prepareForDismissal()` stops the player and deletes the download. The feed goes on.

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
| `VideoTrimViewModel+HandleDragging` | Moves the handles |
| `VideoTrimViewModel+Thumbnails` | Pictures for the timeline |
| `ClipFile`, `ClipWriter`, `ClipTrack` | Write a part of a film in pieces to a plain file |
| `ClipPieces`, `FragmentReader` | Where the pieces come from, and what is in them |
| `TimelineManager` | Converts between time and position, and keeps the selection valid |
| `TimelineView`, `TrimHandle` | The timeline on screen. VoiceOver can move the handles too |
| `TrimmedVideoFile` | Names of the temporary files. Deletes leftovers of earlier runs at launch |
| `BackgroundTime` | Asks iOS for time to finish a download or a save after the app was closed |

## Tests

`TrimDownloadTests`, `StoredTrimTests`, `ClipFileTests`, `VideoTrimViewModelTests`, `TimelineManagerTests`, `TrimmedVideoFileTests`, and the trim tests in `HomeFeedTests` and `RecoveryTests`.
