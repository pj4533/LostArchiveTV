# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview
LostArchiveTV is an iPhone and iPad app (iOS 26 and later) that plays random videos from the Internet Archive with a TikTok-style swipeable interface. Its name on the home screen, and the module that tests import, is `LATV`.

It supports the current iOS and one version back, now 27 and 26. When a new iOS comes out, raise the minimum in the project file and remove code and tests that only the oldest version needed. Tests run on both versions.

### Core Features
- **Home**: random videos from the default feed or from a preset, which holds collections and single videos
- **Swiping**: up for the next video, down for the previous one, in every feed
- **Search**: semantic search with OpenAI embeddings and Pinecone, with a year filter, and similar videos for any video
- **Favorites**: saved videos, newest first, that play as a feed of their own
- **Trim**: save a part of a video to Photos
- **Double speed** while a finger is held on the video
- **Full screen**: on an iPad, and on a phone on its side, one tap leaves nothing but the video and the coloured screen edge
- **Keyboard**: space, arrows and escape on an iPad
- **Settings**: presets, iCloud sync, starting videos at the beginning, a buffer display
- **iCloud sync** of presets and favorites, off until the user turns it on
- Analytics with Mixpanel

## Critical Build Commands

**IMPORTANT: To save context window space, ALWAYS use an agent to run builds and tests. The agent should report back only the specific errors or warnings that occurred.**

```bash
# Build and check for errors (ALWAYS run after making changes)
# NOTE: Use -derivedDataPath .build to store build artifacts locally and avoid conflicts
xcodebuild -scheme LostArchiveTV -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath .build build | xcbeautify

# Run tests (ALWAYS run ALL tests before a change is done)
xcodebuild -scheme LostArchiveTV -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath .build test | xcbeautify
```

- Always pass `-destination`. If that simulator does not exist, pick one from `xcrun simctl list devices available`, and use `id=<UDID>` when two have the same name.
- A full test run takes several minutes, because many tests play real videos.

### Build Process Guidelines
1. **Use an agent for builds**: it runs the build command and reports back only errors and warnings
2. **Fix errors with agents**: when fixing build errors or warnings, use an agent to handle the fixes
3. **Keep context clean**: build logs must not fill the primary context window
4. **Do not get stuck**: work that has failed twice goes to a stronger model, with everything that is known about it

### Checking Swipes in the Simulator
`scripts/swipetest.py` installs the app, swipes through a feed and reports how quickly the videos appeared. Its help text explains every option and figure. It needs Xcode and [axe](https://github.com/cameroncooke/AXe) 2.x.

```bash
scripts/swipetest.py build
scripts/swipetest.py run --feed home --plan "n*30 p*10" --mode pace --every 2
```

To compare two builds, use `run --fixed` and `gate`: generated videos from a server on the Mac, the same in every run. See `docs/preloading_and_cacheing.md`.

`--feed` also takes `search`, `similar` and `favorites`. Set `SIM_UDID` to choose the simulator.

### Checking iCloud Sync
To try iCloud sync without iCloud, launch debug builds in two simulators with `-SyncFolder` and the same folder, see `docs/icloud_sync.md`. `scripts/synccore-check.sh` runs the tests of the sync core on the Mac in seconds.

### TestFlight
`scripts/testflight.sh` archives and exports the committed HEAD in a temporary copy. With `--upload` it also uploads the build. The build number is chosen by `scripts/asc_build_number.py`. The script needs a release configuration outside the repository, described in its first lines, and the API values in the `LostArchiveTV-Dev` scheme. Only upload when the owner asks for it.

## Project Architecture

### Directory Structure
All of these are in `LostArchiveTV/`:
- `Models/` - Data models, presets and preferences
- `Views/` - SwiftUI views
- `Views/Components/` - Reusable UI components, such as the pager and the player buttons
- `ViewModels/` - View models using @MainActor
- `Services/` - Playback queue, networking, storage, export
- `Services/Media/` - The byte store and the other playback methods
- `Services/Sync/` - iCloud sync of presets and favorites
- `Protocols/` - `FeedItem` and `VideoControlProvider`

Tests are in `LostArchiveTVTests/`, with shared code in `Helpers/` and stored data of released versions in `Fixtures/`.

### Key Architectural Patterns
- **One `PlaybackQueue` per feed** owns the videos, their players, preloading, history and recovery. Views and view models read from it and never create a player for a feed. See `docs/preloading_and_cacheing.md`.
- **MVVM**: `BaseVideoViewModel` → `QueueFeedViewModel` → `VideoPlayerViewModel` (Home) or `ListFeedViewModel` → `SearchViewModel`, `FavoritesViewModel`. The lists themselves are `BaseFeedViewModel` → `SearchFeedViewModel`, `FavoritesFeedViewModel`.
- **Protocols at the edges**: `FeedSource` supplies the entries of a feed. `VideoControlProvider` is what the player controls need. `FeedItem` is a row in a list.
- **Playback methods**: a video is played from its address (`direct`), or from the byte store through a `FilmSession` that all its owners share. `PlaybackSwitches` says which methods and kinds of film are on. See `docs/playback_methods.md`.
- **Dependencies are passed in**: a queue takes its feed source, resolver, configuration and connectivity stream. Services take their `UserDefaults`, session settings or address.

### Stored Data
- Everything the user saved is in `UserDefaults.app`: `UserDefaults.standard`, or an empty throwaway domain while the app hosts tests. Do not use `.standard` for it.
- `SavedList` reads the saved lists (favorites, presets). When a part cannot be read, it keeps the rest and leaves a backup of the original.
- The keys and formats are shared with released versions: do not change them. `StoredDataCompatibilityTests` checks this.
- Sync keeps its memory and the copies of the lists in `Application Support/iCloudSync`. The keys and the format of the pages in iCloud must not change either

### Important Files
- `LostArchiveTVApp.swift` - App entry point
- `identifiers.sqlite` - SQLite database with the collections and their video identifiers
- `NOTICE.md` - Licences of FFmpeg and dav1d. Settings > About shows it, and no release may go out without it
- `SecretsTemplate.swift` - Placeholders for the API values. Never put real values in it
- `LostArchiveTV.xcodeproj` - Uses folder references, so new files need no change in it. It may be changed when that is the better way, for example to add a library. Record each change with its reason in issue #205

## Key Services and Components

### Playback
- **PlaybackQueue**: see above. `QueueSlot` is one place in it
- **Proof**, **Need**: The only two reasons to stop trying a video, see `PlaybackQueue+Verdicts`
- **FeedSource**: `RandomFeedSource` for Home, `ListFeedSource` for lists
- **VideoResolver**: Turns an identifier into a playable video and its sources
- **StartPlaces**: Where a video starts: at random, but not where it started the last few times
- **PlayableFileSelector**: Picks the files of an item that iOS can play
- **RowPreparer**: Prepares the videos of list rows before one is tapped
- **VideoPlaybackManager**: Playback controls and clock for the player on screen
- **PreloadingIndicatorManager**: Colours the screen edge from the queue on screen
- **PictureShapes**: Finds the black bars that are part of a file, and proves them before anything is cut off. See `docs/black_bars.md`
- **PictureWatch**: Looks at a film without its bars while it plays, a little ahead of the screen, and brings the whole file back when something is in a bar
- **MemoryBudget**, **MemoryLedger**: How much video data the queues may hold, from the memory of the device and the app. Whoever needs memory for a while reserves it there
- **MethodRouter**, **PlaybackSwitches**: Which ways a video is tried in, and which are switched on
- **FilmSessions**: One `FilmSession` for each file and method, see `PlaybackQueue+Films`
- **RangeStore**, **MediaServer**: Load ranges of films, and serve their pieces to AVPlayer inside the app
- **SwipeMetrics**: `EVT` log lines about swipes and loading, read by `scripts/swipetest.py`. **LandingWatch** counts the stalls after a landing
- **FixedFeed**: Debug builds only. Plays the fixed list of `scripts/fixedfeed.py`

### Data and Search
- **ArchiveService**: Metadata from archive.org, and the choice of random videos
- **DatabaseService**: SQLite interface for collections and identifiers
- **IdentifierSelectionService**: Takes turns between the collections and videos of a preset
- **PresetManager**, **HomeFeedPreferences**: Presets and the settings of the home feed
- **FavoritesManager**: Favorite videos
- **ICloudSync**: Sync of presets and favorites. Whatever lets the user delete a preset, a video in one or a favorite must report it, or it comes back. Only `FolderCloudStore` (debug builds, `-SyncFolder`) and `KeyValueCloudStore` touch a store. See `docs/icloud_sync.md`
- **BlockedItems**: Items that are never played, whatever leads to them
- **SearchManager**: Search and similar videos, with **OpenAIService** (embeddings) and **PineconeService** (vector search)

### Trim
- **TrimDownloadViewModel** downloads the video, **VideoTrimViewModel** runs the trim screen, **VideoExportService** and **VideoTrimManager** export the clip and save it to Photos
- **TrimTimeline**: The selection, the visible part and what fingers do to them, as a plain value. **TimelineViewport** is the visible part
- **FrameSeeker**: Lets the picture follow a finger. **FilmStripCache**: Pictures of the strip

### UI Components
- **ContentView**: The three tabs, and the Similar screens on top of them
- **SwipeablePlayerView**: The player of every feed. **SwipeableVideoView** wraps it for Home, with the error screen
- **PlayerLayout**: Where the video and the UI go. The size of the window decides, never the device or a size class: see `PlayerShape`. Only in an upright, narrow window the UI has room of its own. In all others the video has the whole window and the UI lies on top of it. `SwipeablePlayerView` measures the window once and passes the shape down as `\.playerShape`
- **PlayerUIState**: Whether that UI is shown. One tap on the video hides all of it, and the next brings all of it back. Only the coloured screen edge is always there. There is one for each `AppContainer`. An iPad that turns keeps the UI hidden. With VoiceOver or Switch Control it always stays. Whatever is new on the player needs `.hidesWithPlayerUI()`, or it stays on the picture
- **WidePlayerControls**: The player's controls wherever the video has the whole window, and the keys of a keyboard. Those of AVKit are off there: nobody can tell whether AVKit shows its own. **PlayerRemote** is what they do. The keys reach the whole window: a screen that covers a player and is not one of its own must say so with `PlayerUIState.set(_:_:)`
- **QueuePagerView**: The pages and the swipe gesture. **QueueVideoView** is the video of one page
- **PictureFit**, **PicturePlace**: Make the picture, not the file, as large as the layout allows. While somebody watches, the video grows once at most, and only after `PictureWatch` has seen that nothing is in the bars, except in films wider than 1920
- **PlayerHost**: Holds the system player of a page and says where its controls go upright. Without it they depend on where the page was built
- **SearchFeedView**, **FavoritesFeedView**, **SimilarView**: The lists that open a player
- **VideoTrimView**: The trim screen. **TrimTimelineView** is its strip with handles, zoom and VoiceOver, **TrimStripGestures** its recognisers
- **RowPlaces**: Keeps the rows of the favorites in their place when another device adds some above them
- **HomeTab**: The home feed. `ContentView` puts the loading animation on top of it, the tab bar and the edge
- **FirstSignalView**, **SignalArtwork**, **SignalWorld**, **SignalTheme**: The six full-screen loading animations. They are copied from the owner's app Surf and meant to stay the same as there
- **LoadingCover**: Where they are shown: until the first video of Home, in a new search and Similar, and for a video opened from a list that takes longer than 0.4 s. The screen opens from its centre when there is something to see, for a video when `QueueSlot.isOnDisplay` says that its picture is there. Swiping never shows them
- **RetroEdgePreloadIndicator**: The coloured screen edge. A tap on the video never hides it. Only while the device turns, the pulsing one is not there

Never start an endless animation with `withAnimation`: every layout change of the same moment is then repeated for ever too. Use `.animation(_:body:)` on the one modifier. `EndlessAnimationTests` checks this.

## Testing Requirements
- **Use Swift Testing framework** (not XCTest)
- **Tests must run the app's real code**, with real media, players and local servers where possible. Test doubles are allowed to force an error or a timing that cannot be produced reliably. A test that only checks a double proves nothing
- See each new test fail without the change it covers
- Follow `[ServiceName]Tests.swift` naming convention
- Structure tests with clear Arrange/Act/Assert pattern
- Never use `UserDefaults.standard` in a test. `TestDefaults` gives each test an empty domain of its own
- A suite that plays videos or measures time goes into `extension QueueSuites` (`Helpers/TestGroups.swift`), which runs its tests one at a time. Only tests that mainly wait go into `extension WaitingSuites`, which runs two at a time, before the others. They must not check how long something takes, how often a player waited, where it is in the film, or anything that the whole app shares. When in doubt, use `QueueSuites`
- Every second that a test waits is a second of the full run. Wait with `eventually` for what has to happen, and use a fixed time, with `always`, only for what must not happen
- Test media is generated, and `TestVideoServer` and `LocalServer` stand in for slow or failing servers. Tests must not need the internet

## Code Style Rules
1. **Always use SwiftUI** for UI components
2. **Always use @MainActor** for ViewModels
3. **Always use Codable** for data models
4. **Always handle errors explicitly** with try/catch
5. **Always run build command** after making changes
6. **Change the .xcodeproj file only when it is the better way**, and record it in issue #205
7. **Never use force unwrapping** - use optional chaining
8. **Use OSLog** for structured logging
9. **Follow Swift naming conventions** (camelCase)
10. **Extend base classes** (BaseVideoViewModel, BaseFeedViewModel) for consistency

## Environment Setup
- For development, put the API values into the environment variables of a scheme named `LostArchiveTV-Dev`, which must not be shared. `EnvironmentService` reads them first and falls back to `Secrets`
- Do not add a `Secrets.swift` next to `SecretsTemplate.swift`: both define `Secrets`. Only CI replaces one by the other
- See `docs/secure_api_keys.md`

## Documentation References

### How the App Works
- **docs/preloading_and_cacheing.md** - The playback queue: preloading, retries and recovery
- **docs/playback_methods.md** - The ways to play a file, their sessions, the queue's rules for them and the switches
- **docs/media_server.md** - The server inside the app and how AVPlayer treats it
- **docs/indexed_films.md** - MP4 fragments made from the index of a file
- **docs/packaged_films.md** - Films that FFmpeg puts into MP4 pieces for AVPlayer, and converts where iOS has no decoder
- **docs/clip_types.md** - Kinds of video files that need special care, their tests, and how to add one
- **docs/black_bars.md** - Black bars in a file: how they are proven, and how the picture is made larger
- **docs/damaged_films.md** - Uploads without a start, an end or an index, and what can be played of them
- **docs/updated_trimming_details_051020205.md** - Trimming and saving a clip: the strip, its gestures and pictures
- **docs/double_speed_playback.md** - Double speed while holding a finger on the video
- **docs/favorites_business_logic.md** - Rules of the favorites
- **docs/preferences_business_logic.md** - Presets and the settings of the home feed
- **docs/icloud_sync.md** - iCloud sync: its rules, the order of the saves, turning on, and trying it without iCloud
- **docs/pinecone_search.md** - Semantic search, similar videos and the index
- **docs/archive_org_api_reference.md** - The archive.org addresses the app uses
- **docs/secure_api_keys.md** - Where the API values come from, in development and in releases
- **docs/xcode_cloud_env.md** - Environment variables in Xcode Cloud

### Swift Guides (general, not about this app)
- **docs/modern-swift.md** - Modern Swift patterns and best practices
- **docs/swift-concurrency.md** - Swift concurrency (async/await, actors, tasks)
- **docs/swift6-migration.mdc** - Swift 6 migration guide and data race safety
- **docs/swiftui.md** - Apple's SwiftUI documentation (very large: search it, do not read it whole)
- **docs/swiftui_dependency_injection.md** - Dependency injection patterns in SwiftUI
- **docs/swift-observable.mdc** - Moving from ObservableObject to @Observable
- **docs/swift-argument-parser.mdc** - Command-line argument parsing in Swift

### Testing Guides (general)
- **docs/swifttesting_documentation.md** - Introduction to Swift Testing
- **docs/swift-observation.mdc** - Apple's Swift Testing documentation, despite the file name
- **docs/swift_testing_timing_patterns.md** - Timing and async patterns in tests
- **docs/testing_async_notification_patterns.md** - Testing notifications and publishers

### Historic
Finished plans and descriptions of code that is gone. They say so in their first line. Do not follow them.
- **docs/app_launch_video_loading.md**, **docs/avurlasset_preloading_management.md**, **docs/how_to_implement_buffering_indicator.md** - Loading before the playback queue
- **docs/convert_to_combine.md**, **docs/notification_architecture_update.md**, **docs/notification_behaviors_baseline.md** - The move from notifications to Combine
- **docs/pinecone_search_implementation_plan.md** - Plan for semantic search
- **docs/refactor_for_testing_improvement.md**, **docs/remove_global_identifiers.md** - Refactoring plans

### Data Files
- **docs/avgeeks_identifiers.txt** - List of video identifiers from the avgeeks collection
- **docs/index.html**, **docs/styles.css**, **docs/CNAME**, **docs/lostarchivetv.gif** - The website
