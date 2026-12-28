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
| `PictureCrop` | The result: how much is black, as fractions of the file. `QueueSlot.crop` has it for the file of the slot |
| `SmallStill` | The small picture that stands in for the film, in the shape of the film |
| `PictureFit` | Where the player goes in the rectangle that the layout gives |
| `ShownCrop`, `PicturePlace` | When a page takes a new crop |

## How the bars are found

1. Every way of playing makes `QueueSlot.picture`, and list rows make one before a tap. It is measured off the main thread. A line is
   black while at most 0.5% of it is brighter than 9 of 255.
2. A picture that is lit up to its edges ends the matter, and nothing is loaded. When it shows bars, or nothing because it is black, a
   title or a dark scene, eight of the Archive's small pictures of the film are loaded: the first two, the last and others from
   between, 40 to 220 kB. Unless one of these fills the file, the others follow, up to 60 from the whole film. A film has about 25, or
   0.7 MB at the most common size; 60 of the larger ones are 1.6 MB. About one film in seven gets this far. Two films are looked at at
   once, the nearest first, and one that somebody has landed on before all others.
3. The bars are cut off when all of this holds, for the sides and for top and bottom separately:
   - one decoded picture and three small ones are lit along both edges, at the same place. Without such a decoded one, five small ones;
   - no picture has anything in the bar. One that does keeps that part, for good. A small picture counts when it shows more than one of
     its own lines more than the decoded one: the line where a bar ends is always lit;
   - every small picture has answered. One that failed is asked for again at the next picture of the film;
   - both bars are the same within 3% of the file. The smaller one is used for both, and twice that is 5 to 80% of the file.
4. Two lines of each bar stay. They are lines of a small picture, up to 2% of the file, when no decoded one was lit.

Text or subtitles in a bar that one of the pictures shows, grey or very uneven bars, films without small pictures and turned videos
therefore keep the whole file. Another copy of a video is another file, and is measured for itself.

Many small pictures are 160 by 110, whatever the shape of the film. Most are squeezed, and fractions stay the same. Others have dark
grey around the film, which is taken away first.

## Where the video goes

The view of the player is never larger than its place. Inside it the video fills (`resizeAspectFill`), which pushes out the bars that
have no room. The still pictures in front of the player do the same, so all lie on each other: the first picture of the film, and the
small blurred one before it. A poster, whose place in the film nobody knows, is shown whole. Without a crop, or when
less than 2% is won, the view has the whole place and the video fits in it.

- On a phone on its side the place is the whole screen. Pictures wider than about 1.87 to 1 reach the rounded corners and the Dynamic Island.
- An upright phone shows films with bars at the sides larger. Bars at top and bottom make no difference there.

## The controls of the system, upright

The system lays its controls out in the safe area of the player's view, and `PlayerHost` says what that is: nothing at the top, and
at the bottom the height of the tab bar, counted from the lower edge of the square. So the time line is at the same height for every
film, also in the lower view of a film with bars at the sides, and clear of the buttons beside the video. Without it the player kept
the safe area of the place where its page was laid out last, which was another one for the first video, after a swipe forward and
after a swipe back.

## When the size changes

It does not grow while somebody watches. A page takes a new crop while it is off screen, while it shows nothing of the film yet, when its place
changes because the phone turns, or when it gets another file. A proof that comes later waits for one of these. The first video of a
launch often shows its picture before the proof is there, and stays whole until then.

A crop that turns out to be wrong is different: when a later picture of the film shows something in the bar, the page on screen shows
that part at once, with a visible change. During a swipe it waits until the pages are at rest.

## What shows the whole file

The trim screen, the saved clip and the full screen of the system. For that the player fits the file again while it is open.

## Known limits

- **Text or a larger scene between the small pictures is cut off**, where the shape of the screen leaves no room for the bar. Nobody looks
  at the film while it plays: a video output would restart it, and films in pieces have no other way. How likely that is depends on the
  number of small pictures. A text that is there for a tenth of the film is missed by all of 25 with a chance of 7%, and by 60 with 0.2%. For a
  twentieth of the film these are 28% and 5%. A single caption or a scene of some seconds in a long film is mostly missed.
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
