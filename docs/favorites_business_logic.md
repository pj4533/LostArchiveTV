# Favorites

Favorites are videos the user wants to find again while browsing. A common use is to collect videos first and add them to a preset later.

## Rules

- Newest first, always, on screen and when stored. Entries without a date, from old versions, come last.
- No duplicates. An item is the same favorite if the identifier is the same. Adding it again does nothing.
- The heart in any player adds or removes the video. It is not offered before there is a video to save.
- The list plays as a feed of its own, and swipes like every other one.
- A favorite that can no longer be played stays in the list and shows a message. It is never removed or skipped silently.
- A favorite plays the file that was saved, starting at the saved position.
- With iCloud sync, all devices have the same favorites. A favorite from another device has no description. See `icloud_sync.md`.

## With iCloud sync

- Favorites can come and go while the list or the player is open. The list keeps its place, and the player goes on with the favorite that followed one that is gone.
- `removeFavorite` reports what the user removed. This is the only way in which a removal gets to other devices. `apply` is for what comes from them, and reports nothing.
- There is one `FavoritesManager.shared` for all windows. Each one writes the whole list, so two of them would undo each other's changes.

## Storage

`FavoritesManager` keeps the list in memory and writes all of it to `UserDefaults.app` after each change, as JSON under `com.lostarchivetv.favorites`. Each entry has:

- the identifier and the collection
- the title and description, as the Archive wrote them
- the permanent address of the video file
- the start position
- when it was added

The key and the format are shared with released versions, so do not change them. New fields must be optional.

`SavedList` reads the list. When an entry cannot be read, the others are kept and the original is backed up under the same key with `.undecodable` at the end. The number of files in an item is not stored, and is looked up when the video plays.

## The code

| Part | What it does |
| --- | --- |
| `FavoritesManager` | The list and its storage |
| `FavoritesFeedView`, `FavoritesFeedViewModel` | The list on screen, 20 entries at a time |
| `FavoritesViewModel` | The player, on a `PlaybackQueue` |
| `ICloudSync` | Carries the list to other devices |
| `RowPlaces` | Keeps the list in its place when favorites arrive above |

## Tests

`FavoritesManagerTests`, `FavoritesPersistenceTests`, `StoredDataCompatibilityTests`, `ListFeedTests`, `ListFeedSourceTests`, `SyncedStoresTests`, `ICloudSyncTests`.
