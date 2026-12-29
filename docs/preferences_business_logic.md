# Settings and Presets

A preset decides what the home feed plays. It has a name, collections, and single videos. Search, similar videos and favorites do not depend on it.

## Which preset is active

- "Use Default" is on after installation. The home feed then plays the preset in `DefaultPreset`, which has the avgeeks collection.
- With "Use Default" off, the selected preset of the user applies. Exactly one is selected as long as there is any.
- When the selected preset is deleted, ALF is selected if it exists, and otherwise the first one.

## Which video comes next

`IdentifierSelectionService` takes turns. Every collection and every single video of the preset counts as one entry. All entries get a turn, in random order, before one comes again. For a collection, a random video of it is picked.

- Videos shown recently and videos that cannot be played are avoided while there is anything else.
- An empty preset plays videos from all collections that are not marked as excluded in the database.
- When a preset has only single videos and none of them can be played any more, the home screen says so.

## When settings change

`HomeFeedPool` compares the old settings with the new ones. The video on screen always stays.

| Change | What happens |
| --- | --- |
| A video was added to the preset | Nothing: what comes next is still right |
| A video was removed | It is taken out of what comes next |
| Another preset, other collections, another start position | Everything that comes next is replaced |

## The ALF preset

It is an example that shows what a preset with a single item does. It is added once, and does not come back after the user deletes it.

It has the same id on all new installations (`SyncSeed.alfID`). One from an older version keeps its random id until sync is turned on. It is not added when it has come from another device, or was deleted there.

## With iCloud sync

Sync is off until the user turns it on.

- Which preset is playing and "Use Default" stay on each device. When the playing preset is gone, one with the same name is selected, and otherwise the rule for a deleted preset applies.
- When the last preset is deleted and "Use Default" is off, the next launch makes an empty "Current". It has the same id on all devices (`SyncSeed.currentID`), so there is only one.
- Every method of `HomeFeedPreferences` that changes a preset changes only what it names, in the preset as it is now, and reports what the user did. What the app does by itself is not reported.

Presets can come, change and go while a screen is open. `PresetManager.reload()` then sends `.presetsReplaced`. A screen for a preset that is gone closes, and the collections screen changes only the collection that was switched. See `icloud_sync.md`.

## Storage

In `UserDefaults.app`. The keys and formats are shared with released versions, so do not change them.

| Key | Content |
| --- | --- |
| `FeedPresets` | All presets as JSON, with the mark for the selected one |
| `UseDefaultCollections` | "Use Default". On when missing |
| `AlwaysStartVideosAtBeginning` | "Start Videos at Beginning". When off, longer videos start at a random point |
| `HasAddedALFPreset` | The ALF preset was added once |
| `EnabledCollections`, `UserSelectedIdentifiers`, `HasMigratedLegacyIdentifiers` | From before there were presets. They are turned into a preset once |

`SavedList` reads the presets. When one cannot be read, the others are kept and the original is backed up.

## The code

| Part | What it does |
| --- | --- |
| `HomeFeedPreferences` | Storage, the selected preset, migration |
| `PresetManager` | What views use to change presets. Publishes the changes |
| `HomeFeedSettingsViewModel`, `IdentifiersSettingsViewModel` | The settings screens |
| `PresetSelectionViewModel` | "Save to Preset" in the player |
| `PlaybackPreferences` | The start position setting |
| `ICloudSync` | Carries the presets to other devices |

## Tests

`PresetManagerTests`, `PresetManagerCombineTests`, `PresetPersistenceTests`, `LegacyIdentifierMigrationTests`, `IdentifierSelectionServiceTests`, `HomeFeedSettingsViewModelTests`, `PresetDetailViewTests`, `StoredDataCompatibilityTests`, `SyncedStoresTests`, `ICloudSyncTests`.
