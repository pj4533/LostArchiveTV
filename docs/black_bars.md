# Black Bars

Many files of the Archive have black bars in them: a wide film in a 16:9 file, or an old one in 4:3 with black at both sides. The app
used to fit the *file* to the screen. On a phone on its side a wide film then had black on all four sides, its own bars and those of
the screen. Now the *picture* is as large as its place allows, where the app can prove where the picture is.

No part of a picture may be lost. Whenever something is in doubt, the whole file is shown.

## The parts

| Part | What it does |
| --- | --- |
| `PictureBars`, `PixelBlock` | The bars of one picture, and whether it is lit along its edges |
| `PictureEvidence` | What is known about one file, and the rule that decides |
| `PictureShapes` | The store. Measures pictures, loads the Archive's small ones, tells the slots. In memory only, 300 films |
| `PictureWatch` | Looks at a film while it plays, 1.5 seconds ahead of the screen, when its bars may be cut off |
| `PictureCrop` | The result: how much is black, as fractions of the file. `QueueSlot.crop` has it for the file of the slot |
| `SmallStill` | The small picture that stands in for the film, in the shape of the film |
| `PictureFit` | Where the player goes in the rectangle that the layout gives |
| `ShownCrop`, `PicturePlace` | When a page takes a new crop |
| `LatePicture` | The first picture of a player that a row or a second server began, for whoever has the player by then |

## How the bars are found

1. Every way of playing makes `QueueSlot.picture`, and list rows make one before a tap. It is measured off the main thread. A line is
   black while at most 0.5% of it is brighter than 9 of 255.
2. A picture that is lit up to its edges ends the matter, and nothing is loaded. When it shows bars, or nothing because it is black, a
   title or a dark scene, eight of the Archive's small pictures of the film are loaded: the first two, the last and others from
   between, 40 to 220 kB. When all of them have answered, the app decides. Unless one of these fills the file, the others follow, up to 60
   from the whole film, and the first one with something in the bar brings the whole file back. A film has about 25, or
   0.7 MB at the most common size; 60 of the larger ones are 1.6 MB. About one film in seven gets this far. Six are on
   their way at once, three for a film. Whenever one is there, the next one is for the nearest film: that on screen, then those ahead, then
   those before. A film that has left the queue, or whose list row has left the screen, asks for no more.
3. The bars are cut off when all of this holds, for the sides and for top and bottom separately:
   - one decoded picture and three small ones are lit along both edges, at the same place. Without such a decoded one, five small ones;
   - no picture has anything in the bar. One that does keeps that part, for good. A small picture counts when it shows more than one of
     its own lines more than the decoded one: the line where a bar ends is always lit;
   - the first eight small pictures have answered. One that failed is asked for again after 1, 4 and 15 seconds, and then every minute as
     long as the film is in a queue or its row on screen;
   - both bars are the same within 3% of the file. The smaller one is used for both, and twice that is 5 to 80% of the file.
4. Beside a bright edge a JPEG leaves a shadow of the picture in the bar. In a small picture that does not count as picture: up to 24 of 255
   bright, at most nine lines wide, and with real black outside it. Whatever reaches the edge of the file counts, and so does anything
   brighter or further out. One pixel of 10 in one of 28 small pictures kept `themindmachinesreel1.mp4` whole for good.
5. Two lines of each bar stay. They are lines of a small picture, up to 2% of the file, when no decoded one was lit.

Text or subtitles in a bar that one of the pictures shows, grey or very uneven bars, films without small pictures and turned videos
therefore keep the whole file. Another copy of a video is another file, and is measured for itself.

These rules were tried on 426 films of the Archive, with up to seven first pictures of each: 98 films lose their bars. Eight small pictures were
never wrong in the 89 films that lost them before the rule about shadows, when the last one was among them. With five, two films
would have lost an end card. In a second sample of 111 films, 38 lose them, and in one of these a later small picture ends the crop that the
first eight allow: `CBBCMorningContinuity…`, with noise of the tape at the upper edge.

## While the film plays

A film whose bars are cut off is looked at four times a second, with a video output. What the small pictures missed, a line of a subtitle
or a scene in another shape, is found there, and the whole file is shown before it is on screen. From then on the film stays whole. Less than half a line does not count, because
pictures of different sizes are rounded differently.

The output is added when the film has played for a second. Then the clock and the picture go on without a break, with all ways of
playing. Added while a film starts it costs 0.1 to 0.3 s. It goes a moment after the film was left, and not when it pauses: a seek that
is under way never calls back without its output. With it the player keeps about eight more pictures, 25 MB for 1920 by 1080 as measured, by calculation
3 MB for 640 by 360. That shows in the memory of the app, which `MemoryLedger` measures. The output gives pictures from as far ahead as
it is asked for, which takes a moment after the start and after a jump.

## The small pictures

Many small pictures are 160 by 110, whatever the shape of the film. Most are squeezed, and fractions stay the same. Others have dark
grey around the film, which is taken away first. That grey can be one or two lines narrower than the shape of the film says, because the
size of a picture has to be even.

They are in the list of files of the item. A favorite that was loaded from the disk gets that list when it is played.

## Where the video goes

The view of the player is not larger than its place, with one exception: with bars on all four sides, on a phone on its side, it is wider
than the screen, because a view that is filled loses something in one direction only. What sticks out is black. The system's captions are in the
middle and stay complete. Upright the system's controls would be cut off, so there the view stays inside. Inside it the video fills (`resizeAspectFill`), which pushes out the bars that
have no room. The still pictures in front of the player do the same, so all lie on each other: the first picture of the film, and the
small blurred one before it. A poster, whose place in the film nobody knows, is shown whole. Without a crop, or when
less than 2% is won, the view has the whole place and the video fits in it.

- On a phone on its side the place is the whole screen. Pictures wider than about 1.87 to 1 reach the rounded corners and the Dynamic Island.
  All others reach the top and the bottom, or both sides, but for the two lines of each bar that stay.
- An upright phone shows films with bars at the sides larger. Bars at top and bottom make no difference there.

## The controls of the system, upright

The system lays its controls out in the safe area of the player's view, and `PlayerHost` says what that is: nothing at the top, and
at the bottom the height of the tab bar, counted from the lower edge of the square. So the time line is at the same height for every
film, also in the lower view of a film with bars at the sides, and clear of the buttons beside the video. Without it the player kept
the safe area of the place where its page was laid out last, which was another one for the first video, after a swipe forward and
after a swipe back. A player opened from a list has no tab bar. There the time line stays above the heart, see
`PlayerLayout.systemControlsInset`, except on the lowest phone, which has no room for that.

## When the size changes

A page takes a new crop at once while it is off screen, while it shows nothing of the film yet, when its place changes because the phone
turns, or when it gets another file.

A film that is opened from a list, and the first video of a launch, often show their picture before the proof is there. Then the picture
grows while somebody watches, in 0.35 s, or at once with Reduce Motion. That happens under these conditions:

- `PictureWatch` has seen that nothing is in the bars, neither in the picture on screen nor 1.5 seconds later. It begins when the film has played
  for a second, so the picture grows about 1.5 seconds after the start, or when the proof comes, if that is later. A film that is paused waits until it goes on. Films wider than 1920 are not looked
  at, and only their small pictures count;
- the pages are at rest and no finger moves them;
- the size has not changed yet since somebody came to the film. It never becomes smaller and then larger again.

The picture on screen counts as seen when it was looked at while it was still ahead: the output mostly has nothing for it any more once
it was asked for a later one. When a look makes the crop smaller, the picture grows to what is left.

The player gets its final size in one step. It is only drawn smaller at first, exactly as large as it was, so AVKit lays it out once
and the main thread does nothing on the way (`PlayerHost.resize`). AVFoundation moves the video to a new `videoGravity` in 0.25 s by itself,
which is switched off for this change. Both together made the video smaller for a tenth of a second before it grew. Upright
the controls of the system are drawn with it.

A crop that turns out to be wrong is different: when a later picture of the film shows something in the bar, the page on screen shows
that part at once, with a visible change. During a swipe it waits until the pages are at rest.

## What shows the whole file

The trim screen, the saved clip and the full screen of the system. For that the player fits the file again while it is open.

## Known limits

- Text in a bar, or a larger scene, can still be cut off for a moment where nobody looks ahead: in the first second or two after a landing or
  a jump, when the small pictures do not show it and the first picture does not either. The same holds for less than a quarter of a second
  anywhere, and for films wider than 1920, which would need too much memory. `PictureWatch` was tried in the simulator only, with iOS 27.2 and 26.2. What it
  costs in power on a phone is not measured.
- One of the first eight small pictures that the server never gives keeps the whole file. One of the others does not, and `PictureWatch` still looks.
- A film that begins with a title in another shape, which no small picture shows, loses a part of it for about a second when it is played from
  its beginning. One in 136 films did: `LibyansIssacharAndJudah…`, 0.8 s. Then the whole file comes back and stays.
- In a film that is not quite still in its frame, the crop can become about 1% smaller some seconds after the picture grew, with a small step.
- A crop that only the later small pictures speak against is on screen for a second or two. That was so in one of the 127 films above.
- A larger scene that is less than one line of a small picture larger, 0.9% of the height at 160 by 110, can lose up to 0.4% at each edge.
- In a wide window with the UI shown, the tab bar lies on the captions of the system. One tap hides it. That was so before.
- The system places captions in the view of the player, so they can lie partly on the picture.
- On an upright phone the view of a film with bars at the sides begins below the upper edge of the square, so the system's upper
  buttons lie on the picture, about 50 points lower than for other films. Nothing public moves them out of the player's view.

## Checking it

`EVT crop` is logged whenever the crop of a file changes. `PictureBarsTests`, `PictureFitTests` and `PictureShapesTests` have the
rules. For the screen, `scripts/fixedfeed.py` generates films with a green line along the edge of the picture:

```bash
scripts/swipetest.py run --fixed --kinds bars
```
