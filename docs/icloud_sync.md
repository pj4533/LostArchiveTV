# iCloud sync of presets and favorites

Issue #219. Sync is off until the user turns it on in Settings > iCloud Sync. While it is off, the app doesn't open the iCloud store at all.

The core in `Services/Sync/` is pure Foundation code and knows nothing about the screens or the stores of the app. `ICloudSync` connects it to them.

## The idea

- The lists in `UserDefaults.app` stay the original. iCloud only carries messages about them.
- Each device writes only its own pages. It never changes those of another device.
- `SyncState.join` is the only merge. It gives the same result in every order, however often it is done. Late, old, repeated or partial data only means that less is known.
- What is missing is unknown. It is never taken for deleted. Something leaves a list only through a removal mark, and marks only come from a decision of the user.
- A removal covers only the additions that it has seen. An edit made elsewhere at the same time wins over a deletion.

Not synced: which preset is playing, the setting for the default feed, and the description of a favorite.

## Files

| File | Holds |
| --- | --- |
| `SyncStamp` | `Presence` (is it in the list?), `Field` (a value that can be edited), `Ticker` |
| `SyncState` | Everything that is known about both lists, `join`, the pages |
| `SyncLists` | From the lists of the app to the state (`absorb`) and back (`lists(keeping:)`), `remove`, `revive`, `fold` |
| `SyncPage` | The stored format, the keys, and `CloudReading`: what the store shows at one moment |
| `SyncStart` | Turning on: what was found, whether to ask, and the full result of each answer |
| `SyncCycle` | Everything while sync is on. `run` says what to do and changes nothing itself |
| `SyncFiles` | The memory of sync, and copies of the raw lists |
| `CloudStore`, `KeyValueCloudStore` | The store. Only the second one names `NSUbiquitousKeyValueStore` |
| `ICloudSync`, `ICloudSync+Start` | The controller: when to run a cycle, the saves, timers, status, copies. The second file turns sync on |
| `SyncTexts` | Every text about sync that has numbers or names in it |
| `FolderCloudStore` | Debug builds only: a folder instead of iCloud |
| `ICloudSyncView`, `SyncChoiceView` (in `Views/`) | The screen in Settings, and the question |

## In iCloud

Keys are `s1.<device>.<page>` with 8 pages for each device id, and `s1.reset`. Debug builds use `s1d.` instead of `s1.`. A value is one byte that says how it is packed, then compressed JSON (`SyncPage`).

Neither the keys nor the format may change. A new field is optional, and nil means unknown. A change that older apps would misread needs a higher `minimum`: they then stop and ask for an update.

A device gets a new id each time sync is turned on, when a backup was put onto another device, and when one of its own confirmed pages is missing. So old marks can't touch what the user has just decided, and nothing is written over that was not read.

## The order of the saves

Whoever carries out `SyncStep.apply` has to keep this order. `ICloudSync.carryOut` does it, and `SimulatedDevice` in the tests of the core.

1. If the lists change: save the memory with `incoming` set to the new state, and with the old `state`.
2. If something is removed: keep a copy. Without a copy nothing is changed.
3. Save the presets, then the favorites.
4. Save the new memory.
5. Write the pages, and read them back.

An answer about another library (`SyncMemory.adopt`) needs the same order. Without step 1, a kill between 3 and 4 makes things that have just arrived look like additions of the user. When they are deleted elsewhere, they come back.

A deletion of the user is noted with `SyncMemory.note` after its list was saved.

## Turning on

1. The app looks in iCloud, for up to 15 seconds, and longer when the first download arrives. Nothing is written.
2. Nothing found: the user can start with this device or keep waiting. What arrives later is asked about.
3. Something found: Merge Both, Use iCloud or Use This iPhone, each with the exact numbers of what it adds and removes. A choice that removes nothing is not offered, because it is the same as merging. A device without own presets and favorites takes what is there, and equal lists are not asked about.
4. An answer only counts for the numbers that were on screen. If something has changed, the user sees the new ones.
5. A copy of both lists is kept before anything changes. "Use This iPhone" also keeps a copy of what iCloud had.

Two devices that both started alone have two libraries. Then the first one that sees the other asks the same question. Its status is "Needs Your Choice", and an orange dot is on the Settings button.

## While it is on

A cycle runs after a launch, when the app comes to the front and when it leaves, 2 seconds after a change of the user or a notice from iCloud, and with "Sync Now". Pages are written at most every 10 seconds, except when the app leaves.

`HomeFeedPreferences` and `FavoritesManager` tell the controller what the user did: `onUserRemoval` names what was removed, and `onUserChange` says that something else changed. What the app does by itself (the ALF preset, migration, what sync brings) is not reported. A new way for the user to delete something must report it. Otherwise it comes back.

Another iCloud account, a store that is empty, a newer format or a memory that can't be read pauses sync. The lists stay as they are.

## Copies

Settings shows the copies on this device, and a tap puts one back. That turns sync off first, so no other device changes. A copy has the exact bytes of both lists. "Use Default" is not put back.

## Large removals

More than half of the presets (from 2), of the favorites (from 10) or of the videos of one preset (from 10) within a day is held until the user answers. Everything that arrived that day counts together, so it does not matter in how many pieces it comes. Up to half can be gone by then. "Keep Them" brings that back too.

## Signing

`LostArchiveTV.entitlements` has the entitlement for the key-value store. The App ID needs the iCloud capability in Apple's developer account. Without the entitlement the app runs and never syncs, so `scripts/check_icloud.sh` looks into the signed app. `scripts/testflight.sh` and `ci_scripts/ci_post_xcodebuild.sh` call it and stop a release without it.

## Trying it without iCloud

Debug builds take a folder of the Mac instead of iCloud. Two simulators with the same folder sync with each other:

```bash
xcrun simctl launch <UDID> com.saygoodnight.LostArchiveTV -SyncFolder /tmp/latv-sync
```

Its memory and copies are kept apart from the real ones. Delete files in the folder to see what happens when data is missing.

## Tests

`ICloudSyncTests` runs the controller with the real stores of the app, two or three devices on one `FakeCloud`. `SyncedStoresTests` checks what the stores report and take over, `SyncTextsTests` the numbers in the texts.

`scripts/synccore-check.sh` runs the tests of the core on the Mac in seconds. `SYNC_RUNS=1000` makes more random runs, and `SYNC_SEED=20` repeats and prints one of them. `FakeCloud` stands in for iCloud. It can hold values back, repeat them, mix up their order, refuse them and forget them.
