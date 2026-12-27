# Films played from their index

`IndexedSession` plays an MP4 or QuickTime film in fragments that the app makes from its index. AVPlayer alone loads the whole index
first, up to 26 MB, and reads picture and sound through one connection, also when they lie far apart in the file. How fragments get to
AVPlayer is in `docs/media_server.md`.

| Part | What it does |
| --- | --- |
| `MP4Index`, `MP4SampleReader` | Where every sample is and when it is shown |
| `FragmentPlan` | Where to cut: at keyframes, 0.5 to 2 s apart where the film has them |
| `SampleEntry` | The description of picture or sound as AVPlayer takes it |
| `FragmentWriter` | The header and the fragments |
| `IndexedFilm` | An open film. Makes any fragment, and the first picture without a player, at the time when its keyframe is shown: in HEVC that can be after the start of its fragment |
| `IndexedSession` | Loads, keeps and shares fragments, and answers `MediaServer` |
| `StoredIndex` | Reads the index in pages of 16 kB, not in the blocks of the store |

## What AVPlayer demands

- **One run of samples per track in a fragment.** With one for each chunk it refuses the fragment (-19602).
- **An edit list in the header, although it changes nothing.** Without one AVPlayer takes the first 2112 samples of AAC sound for the
  start-up of the encoder, and the sound comes 48 ms early.
- **`hvc1` and `avc1`** instead of `hev1` and `avc3`, with the parameter sets in the header.
- **`.mp3`** for MP3, which MP4 files mark as a kind of AAC.
- **Picture and sound in every fragment**, when the film has both. At a fragment that lacks one of them, AVPlayer stops as if the film
  had ended, or stands still for ever after a jump to it. Where the sound is missing there is silence in the same codec
  (`SampleEntry+Silence`), and where the picture is missing, the last keyframe stands. A film whose silence is not known is refused.
- **No gap in the sound.** AVPlayer plays one packet right after the other, whatever their times say, until the next jump. A pause of 1.5 s
  in one packet made all sound behind it come 1.5 s early, and what is left of many small holes adds up. So nothing is left.
  `SoundLayout` gives each pause the number of silent packets that brings the sound nearest to its time, counting from the start of the
  film, and moves the sound itself by the rest: at most half a packet (11 ms at 48 kHz), and never more than 32 ms early. `SilentPackets`
  counts the silence back from the sound behind it, through all fragments between. Before the first sound that is exact. Kinds whose
  silence is not known are refused when their pauses together would make sound more than 45 ms early.
- **HE-AAC that the header names is stated 962 samples later** (`SampleEntry.isEarlyBy`, 20 ms at 48 kHz). AVPlayer leaves out that
  much more of it at the start. In one start of several, and after most jumps up to the next fragment, it does not, and the sound is 20
  ms late. MP3 gets 1058 samples (24 ms at 44.1 kHz). Until the second fragment begins, it is 12 ms late, and up to 90 ms at 22 kHz.
  The silence of HE-AAC is HE-AAC too: with plain AAC in between, Apple's decoder lost a packet of 43 ms now and then.
- **One duration and one size for all samples of a run that are alike.** In uncompressed sound every moment is a sample. With a row for each,
  AVPlayer took longer to read a fragment of 2 s than to play it, and stood still after a jump.

All times in fragments are 10 s later than in the film, because they cannot be negative. AVPlayer counts from the first.

## What is refused

`open()` throws `MP4Error` for a film that cannot be played this way as it should be. That says nothing about other ways. Refused are
kinds of picture or sound that are not in `CarriedFormats`, more than one sound track that is switched on, a track with several
different descriptions or edits, a film that begins more than a second after a keyframe, and more than 60 s or 8 MB between
keyframes. Nothing is ever left out silently.

An upload that broke off is as long as what there is of it: the last sample of every fragment on the list is in the file.

A damaged index can promise anything. `MP4Error.tooLarge` stands for films of more than 48 hours or 100,000 fragments, fragments of
more than 32 MB, or of a million samples of sound, and single samples of more than 16 MB. Nothing is loaded for them.

## Listening to a player in tests

`WatchedPlayer` looks at the pictures of a player and listens to its sound, which `AVPlayerItemSampleBufferOutput` gives from iOS 27
on. Before that, nothing can be heard of a film in fragments, and the tests there check the pictures, and that the item has no
error. With sound that it cannot decode (FLAC), AVPlayer reports an error on iOS 26, and plays on in silence on iOS 27. A tap on the whole mix heard
the same on a Mac, but nothing in a simulator.
