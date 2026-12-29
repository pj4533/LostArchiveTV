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

The set of an earlier id of this device is deleted once the present pages are confirmed and contain all of it (`SyncMemory.outdated`). A set that was found missing or damaged, or that may belong to the phone a backup came from, is never deleted (`unread`). When there is no room to turn sync on, the old sets of this device don't count, and go as soon as the new pages were read back.

Reading a page costs time on the main thread, so `SyncPageCache` keeps what was read, by its bytes.

## The order of the saves

Whoever carries out `SyncStep.apply` has to keep this order. `ICloudSync.carryOut` does it, and `SimulatedDevice` in the tests of the core.

1. If something is removed or joined: keep a copy. Without a copy nothing is changed.
2. If the lists change: save what is coming (`SyncMemory.expecting`). This is the old memory with the new state as `incoming`, and with the libraries and the window of the guard.
3. Save the presets, then the favorites.
4. Save the new memory.
5. Delete old sets of this device, write the pages, and read them back.

An answer about another library (`SyncMemory.adopt`) has the same order. When a step fails there, the lists and the memory are taken back, because the user reads that nothing was changed. Turning on does the same: when the memory can't be saved after the lists, the old lists are saved again and sync stays off.

Without step 2, a kill between 3 and 4 makes things that have just arrived look like additions of the user. When they are deleted elsewhere, they come back. Without the libraries in it, the same question is asked again after a kill, and "Merge Both" then carries out half of the first answer. Without the window, the guard forgets what was just removed.

A deletion of the user is noted with `SyncMemory.note` after its list was saved.

## Turning on

1. The app looks in iCloud, for up to 15 seconds, and longer when the first download arrives. Nothing is written.
2. Nothing found: the user can start with this device or keep waiting. What arrives later is asked about.
3. Something found: Merge Both, Use iCloud or Use This iPhone, each with the exact numbers of what it adds and removes. A choice with the same result as merging is not offered, and the screen says why. A device without own presets and favorites takes what is there, and equal lists are not asked about.
4. An answer only counts for the numbers that were on screen. If something has changed, the user sees the new ones.
5. A copy of both lists is kept before anything changes. "Use This iPhone" also keeps a copy of what iCloud had.

"Merge Both" has to pick one name when a preset has two. Turning sync off keeps the names of that moment (`SyncMemory.namesWhenOff`). A preset that still has its name from then was not renamed here, so the name in iCloud stays. Any other name of this device counts as the newer one, also at the very first turning on.

Two devices that both started alone have two libraries. Then the first one that sees the other asks the same question. Its status is "Needs Your Choice", and an orange dot is on the Settings button.

Both devices can answer at the same moment. Then both answers count, and nothing goes that one of them keeps: "Merge Both" and "Use iCloud" add again what they keep. So "Use iCloud" on both devices ends with everything from both. Only "Use This iPhone" removes something on the other side.

## Presets with the same name

Merging joins two presets with the same name. One id goes, and what was in it goes on under the other. On another device this looks like a removed preset, so `SyncState.joins` looks for a preset with the same name that knows everything the removed one had. Such a preset is not counted as removed, neither by the guard nor in the texts. A copy is still kept.

## Presets that the app makes

The app makes the preset "ALF" once, and an empty "Current" at each launch without any preset when the default feed is off. Both have the same id on all devices (`SyncSeed.alfID`, `SyncSeed.currentID`), so there is only one of each. An ALF from an older version has a random id, and gets the fixed one when sync is turned on.

Such a preset is no edit of the user while nobody has put anything into it (`SyncSeed.isUntouched`):

- It changes nothing in what another device has made of the same preset: not the name, and no video comes back. This holds when sync is turned on, with and without a question, and in a cycle. Only "Use This iPhone" takes the device's presets as they are. `SyncState.Seeds` has the rules.
- It is not counted as removed or changed in any text, and it is no loss for the guard.
- When both sides have made different things of one and given it different names, they stay two presets at the first turning on: the one of this device gets a new id.

A preset that was deleted and is made again under its id starts with what it has now. What it held when it was deleted stays deleted (`absorb`). This is the "Current" after the last one was deleted, a preset from a copy that was put back, and an ALF that Merge Both brings back.

## While it is on

A cycle runs after a launch, when the app comes to the front and when it leaves, 2 seconds after a change of the user or a notice from iCloud, and with "Sync Now". Pages are written at most every 10 seconds, except when the app leaves.

`HomeFeedPreferences` and `FavoritesManager` tell the controller what the user did: `onUserRemoval` names what was removed, and `onUserChange` says that something else changed. What the app does by itself (the ALF preset, migration, what sync brings) is not reported. A new way for the user to delete something must report it. Otherwise it comes back.

Another iCloud account, a store that is empty, a newer format or a memory that can't be read pauses sync. The lists stay as they are.

## Copies

Settings shows the copies on this device, and a tap puts one back. That turns sync off first, so no other device changes. A copy has the exact bytes of both lists. "Use Default" is not put back.

## Large removals

More than half of the presets (from 2), of the favorites (from 10) or of the videos of one preset (from 10) within a day is held until the user answers. Everything that arrived that day counts together, so it does not matter in how many pieces it comes. Up to half can be gone by then. "Keep Them" brings that back too, with everything that was in a removed preset, and puts all of it back on the other devices. The screen says so.

## Known limits

- A backup from just before a sync, put back on the same device: something that was deleted between the two can come back. The same goes for something that is deleted right after putting it back, before the first cycle, when another device had changed it since the backup: that change wins, because the deletion has not seen it.
- The app is stopped in the middle of a cycle that brings a video into a preset, and the user deletes that preset before the next cycle: the video goes with it, although the user never saw it.
- A backup from before the first confirmation of a device's pages, put back while the store is still empty: the device writes over its own newer pages. What only these said is lost in iCloud, but not on devices that have read it.
- Another account that was signed in while the app did not run is noticed when the system says so at the launch. If it doesn't, the store looks like one that was emptied.
- Sets of a deleted app stay in iCloud. Nothing shows that nobody uses them any more.
- When the pages of a merge arrive one after the other, a joined preset can look like a removed one for a moment. The question goes away with the rest of the pages.
- When "Merge Both" is answered while a deletion on the other side is still on its way, the deleted item comes back. The answer says that it keeps everything.
- Two devices that both started alone, each with a preset of the app that the user has renamed and filled differently: these have the same id in both libraries, so they become one preset with the videos of both and one of the names. At the first turning on they stay two.
- A "Current" that is deleted and made again at the next launch, while another device adds something to the old one and has not heard of the deletion: the result has the new name and only what was added since.
- The favorites list can flicker for one frame when it is kept in its place. It ends in the right one.

## Signing

`LostArchiveTV.entitlements` has the entitlement for the key-value store. The App ID needs the iCloud capability in Apple's developer account. Without the entitlement the app runs and never syncs, so `scripts/check_icloud.sh` looks into the signed app. `scripts/testflight.sh` and `ci_scripts/ci_post_xcodebuild.sh` call it and stop a release without it.

## Trying it without iCloud

Debug builds take a folder of the Mac instead of iCloud. Two simulators with the same folder sync with each other:

```bash
xcrun simctl launch <UDID> com.saygoodnight.LostArchiveTV -SyncFolder /tmp/latv-sync
```

Its memory and copies are kept apart from the real ones. Delete files in the folder to see what happens when data is missing.

## Tests

`ICloudSyncTests` runs the controller with the real stores of the app, two or three devices on one `FakeCloud`. `SyncSeedTests` does the same for the presets that the app makes. `SyncedStoresTests` checks what the stores report and take over, `SyncTextsTests` the numbers in the texts.

`scripts/synccore-check.sh` runs the tests of the core on the Mac in seconds. `SYNC_RUNS=1000` makes more random runs, and `SYNC_SEED=20` repeats and prints one of them. `FakeCloud` stands in for iCloud. It can hold values back, repeat them, mix up their order, refuse them and forget them.
