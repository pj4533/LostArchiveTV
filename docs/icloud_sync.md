# iCloud sync of presets and favorites

Issue #219. This page describes the core in `Services/Sync/`. It is pure Foundation code and knows nothing about the screens or the stores of the app.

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

## In iCloud

Keys are `s1.<device>.<page>` with 8 pages for each device id, and `s1.reset`. Debug builds use `s1d.` instead of `s1.`. A value is one byte that says how it is packed, then compressed JSON (`SyncPage`).

Neither the keys nor the format may change. A new field is optional, and nil means unknown. A change that older apps would misread needs a higher `minimum`: they then stop and ask for an update.

A device gets a new id each time sync is turned on, when a backup was put onto another device, and when one of its own confirmed pages is missing. So old marks can't touch what the user has just decided, and nothing is written over that was not read.

## The order of the saves

Whoever carries out `SyncStep.apply` has to keep this order. `SimulatedDevice` in the tests does it.

1. If the lists change: save the memory with `incoming` set to the new state, and with the old `state`.
2. If something is removed: keep a copy. Without a copy nothing is changed.
3. Save the presets, then the favorites.
4. Save the new memory.
5. Write the pages, and read them back.

An answer about another library (`SyncMemory.adopt`) needs the same order. Without step 1, a kill between 3 and 4 makes things that have just arrived look like additions of the user. When they are deleted elsewhere, they come back.

A deletion of the user is noted with `SyncMemory.note` after its list was saved.

## Large removals

More than half of the presets (from 2), of the favorites (from 10) or of the videos of one preset (from 10) within a day is held until the user answers. Everything that arrived that day counts together, so it does not matter in how many pieces it comes. Up to half can be gone by then. "Keep Them" brings that back too.

## Tests

`scripts/synccore-check.sh` runs the tests of the core on the Mac in seconds. `SYNC_RUNS=1000` makes more random runs, and `SYNC_SEED=20` repeats and prints one of them. `FakeCloud` stands in for iCloud. It can hold values back, repeat them, mix up their order, refuse them and forget them.
