# Double Speed

Holding a finger on the video plays it at double speed, in every feed.

- It starts after one second, with a haptic tap. "2× Speed" is shown at the top for as long as it lasts.
- Lifting the finger returns to normal speed.
- Moving to another video ends it. A new video always starts at normal speed.
- With VoiceOver, both changes are announced.

## The code

| Part | What it does |
| --- | --- |
| `DoubleSpeedGesture` | The gesture, the haptic tap and the announcements. Works next to the swipe |
| `FastForwardIndicator` | The label at the top |
| `VideoControlProvider` | `setTemporaryPlaybackRate(rate:)` and `resetPlaybackRate()` |
| `QueueFeedViewModel` | Ignores the gesture while the video is not ready, because setting a rate starts a player |
| `PlaybackQueue.followRate` | Loads a film from the byte store twice as far ahead. A file loads ahead by itself |
