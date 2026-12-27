# Damaged films

Some uploads are damaged, and no player opens them, although the film is in them, at least in part. `DamagedFilm` gives such a file as an
intact one (`RestoredFile`): a few bytes that are made anew, and the bytes of the file as it is. Nothing is written to disk. `PackagedFilm`
asks it for every file, `IndexedSession` only when it finds no index. Intact files cost no extra request.

All figures are from files of the Internet Archive that were looked at in December 2026.

| Damage | How it is recognised | What is played | Real films |
| --- | --- | --- | --- |
| Only the end arrived | An index near the end that names more bytes than there are before it | From the first keyframe on that is there, with its sound | 16 of 20 `PeriscopeFilm` files |
| Start overwritten, index at the start | No header, but the tables of the first track | Everything | `TheEmpressofChina30Oct2017` |
| Start overwritten, index at the end | A web page, and a whole index at the end | From the first whole keyframe on | None known, only a clip |
| Start of a Flash file altered | No header, but three whole tags in a row within 64 kB | From that tag on | 26 of `g4tv.com` |
| No index | Boxes lead to the end, and none is an index | The pictures, if they are of a known kind | `PeriscopeFilm` |

## Only the end arrived

The index names positions in the whole film. The last sample ended where the index began, so what is missing is the difference. The
lengths inside three pictures are compared with the index before anything is believed. `IndexWriter` writes a new index of what is there.
In uncompressed sound every moment is a sample, 2.9 million in a minute, so sound is counted in stretches of equal samples (`MP4Stretch`).
Sound before the first picture is left out, and sound
that begins after it keeps its distance: many films store their sound a little ahead, so the first of it did not arrive. Less than two seconds of picture are refused: in four files only the sound and the last
40 black pictures are there.

## Start overwritten

`LostIndexFront` makes new headers of exactly the lost length, so that everything behind them keeps its place. The other tracks tell how
long the film is, and from that comes the speed of the first. Its edits are lost. For pictures they are worked out. Sound can be 20 to 50 ms
late.

The Flash files hold VP6 with MP3, so they play only where the packager converts pictures.

## No index

Each H.264 picture says how long it is, so the pictures can be followed from the first to the last. `UnitStream` puts start codes in the
place of the lengths, which are equally long, and the packager reads that as plain H.264. It also finds the next picture from any place.

What the index alone knew is how to decode the pictures. Films of one maker share it, so `UnindexedFilm+Known` holds the three
descriptions of the `PeriscopeFilm` uploads. One is taken only when 100 pictures decode with it without an error. A wrong one failed by
picture 24. When the system gives no decoder, as in the background, `open()` throws `UnindexedFilm.NoDecoder`: nothing is known against the
film then, and the next call tries again. A film of another maker needs its own description, taken from an intact film of the same series.

**These films are silent.** In the known ones all sound lies behind all pictures, and the upload stopped before it. `hasLostSound` and
`PlaybackRoute.isSilent` say so. The length is an estimate from counting pictures in eight places, up to a third too long. The film ends
where the pictures end.

## What cannot be done

- **Sound without an index.** Packets of AAC in MP4 state neither their length nor where they begin. `73032CrusadeInThePacificPt.14` has
  two thirds of its sound, and is refused rather than played without it. It would take a parser for the whole AAC syntax, and
  reading all 14 MB of the sound from its beginning before a jump.
- **Pictures of an unknown kind without an index**, such as `tobacco_ffkg0343`. Nothing in the file says how to decode them.
- **Files of zeros**, such as 37 of `g4tv.com`. Nothing arrived.

## Tests

`DamagedFilmTests` compares what is restored with the whole film, sample by sample. `PackagedDamageTests` and `IndexedDamageTests` look at
the fragments. `DamagedPlaybackTests` plays every kind in AVPlayer from its start, with a jump, to its end, packaged and, where that is
possible, from its index. Its films turn white and sound a tone at the same moments, so a picture or a sound in the wrong place is noticed.
`DamagedQueueTests` takes damaged films through a feed, the background and the trim screen.
