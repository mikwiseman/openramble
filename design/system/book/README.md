Hold a key, talk, let go, and the words are there. The design does the same: it is nearly empty, it answers at once, and it goes away. Use this when you add or change anything a person sees in Ramble, on any platform. Start with the section **Adding a feature**. **On every platform** says where each part is in the code.

## What it feels like

- **Calm.** One window, one page, one sentence. The page is mostly empty, and what is there is worth reading.
- **Plain.** Black words on white paper and one typeface. No pictures that only decorate, no tiles, no badges.
- **True.** What moves means something: the reeds are the voice, red is the open microphone, a tall bar is a day with many words. The sentence on Home says what is so right now.
- **Quick.** It answers in the frame of the press. Nothing waits for an animation, and nothing shows a spinner.
- **It asks for nothing.** Most people never open Settings. A feature works by itself, or shows up only where it is needed.

## The grass has one place

The reeds, or the grass, are the one picture that moves. They show how loud the person speaks, and that means something only where the microphone is open for them.

- **The grass moves in one place: in the dictation window while Ramble listens.** There it shows the person's voice. A page that listens by itself, such as the lesson of the voice, shows the same small sign, never a field of its own.
- Nothing decorative is made of grass or strokes: not at the foot of a page, not for progress, not for waiting, not for an empty page, not behind numbers.
- While Ramble writes there are three plain dots, and the word "Writing" after them.
- Steps and progress are a plain line. Numbers are plain bars.
- Three things made of strokes stay, and no fourth comes: the sound of a dictation or a recording where it is played, the two small pictures on the cards on Home, and the mark of Ramble with its signs. The game and the picture of a year are pages of their own that a person opens on purpose.
- The Mac follows this. Windows, Linux, the phones and the browser follow when each is next worked on.

## Two layers

**What is read lies on paper. What is pressed floats over it.** This says of every part where it stands and what it is made of. Everything stands on the ground through which the desk shines, and only a page of long text is paper from edge to edge.

- **Paper.** Where long text is read, the page is `sheet`: solid, still, and from edge to edge. Nothing shows through it. That is one dictation, one recording, words as they are said, and the game.
- **Panes.** Every other page lets the desk through: Home, the Dictionary, Settings, Numbers, recording the screen, the lesson of a voice and the first run. Its title stands on the ground, and each group of rows, a field and a chart lie on it as a pane of light paper. No pane lies on another one. A click in the list never changes the colour of the room, except to a page that is read.
- **Glass.** What floats is the system's own Liquid Glass. Ramble draws none of its own. To what floats over other apps it adds a fine line of light on the edge and a soft shade outside it, because that has to stand out from any page. Only the one main button has a colour, and that is `ink`. Glass is never tinted to make words readable: in the dark a tint turns light over a white page. A sheet of paper on the glass does it.
- **One dock for each page.** What can be done with a page stands in one bar at its foot: its sound first, then the main button, then the rest behind three dots. The words scroll away under it. A page on which there is nothing to do has no dock. Words fade where something floats over them, and at the edges of a page that lets the desk through, and nowhere twice. On paper more paper lies over them. Where the desk shines through a strip of paper would show, so there a mask that stands still does it (`DeskFade`). Glass sees nothing from inside a mask: what scrolls there lies flat, and the title with its buttons stands over it.
- **Never glass on glass.** What stands inside something that floats lies flat: the buttons in a dock, the tabs in a sheet. What floats over the list is paper with a fine edge, because the list is glass: Record, what is said over it, and the button that hides the list. Over a page the same things are glass.
- **Glass is for what is pressed and stands free.** A button in a row, in a card, in a form or in a line of words lies flat. What only says something, such as the sign of an open microphone, is never glass.
- **A window is no control.** The ground of these pages is the Mac's own material for a window (`StageGround`) and not glass: the desk shines softly through it, and the buttons on it can be glass. Every small word on it is `ink` or `secondary`, never `caption`. From there to a page of paper the ground fades with the page.
- **Glass that comes, comes out of glass.** What is said over Record flows out of it and back, and the dots of Numbers widen into the question that was chosen (`FloatingGroup`). With Reduce Motion it is only there.
- **No page of long text stands on glass.** The list does, because there is little to read there, and about two thirds of its ground is paper. The dictation window lies over other people's words, so enough paper lies on its glass (`PaperOnGlass`) that nobody can read what is behind it and everybody can read what is on it. Along the edge the glass stays clear.
- **A sheet and a popover have no ground of their own.** The system gives them one.
- **Everything works without glass.** On an older system, with Reduce Transparency and with more contrast, the same things are paper with a fine edge.

On the Mac all of it is in `Floating.swift`: `floats` gives a thing its glass, `floatsOverApps` gives it to what is read over other people's pages, with a sheet of paper in it, `.dock` lays the bar, and `SidebarGround` is the ground of the list. `isOnGlass` says that something lies on that. Nothing else asks for glass.

These rules, and every line below that says "on the Mac", are the Mac's for now. Windows, Linux, the phones and the browser follow when each is next worked on, each with the material that it has. Until then their window is a `ground` with one `sheet` on it, `window-margin` from the edge, with corners of `sheet-round`.

## Five moves

Everything a person can do is one of five things, and each looks like only one of them. This is the most important rule here.

| Do this | It looks like | Part |
| --- | --- | --- |
| Press | A pill | `Pill` |
| Change | A word in a soft capsule with two arrows. In a large sentence, an underlined word | `ChangeWord` |
| Turn on or off | A switch at the end of a row | `SwitchRow` |
| Go somewhere | A row | `SideList` |
| Look at it another way | A tab beside its others, with a block on the chosen one | `TextTabs` |

There is no sixth. No checkboxes, radio buttons, drop-down boxes, sliders, steppers, chips, toolbars, accordions, or links in the middle of a text. What seems to need one is a word with a menu, or is not needed. The one slider is the level of the microphone on the Mac: it is the Mac's own control, and stands where a person whispers.

Off the Mac every word that can be changed is underlined, and the chosen tab has a line under it, until each platform is next worked on.

## Where things stand

- One window, with the list on the left and one page beside it. On the Mac the list stands on glass, the page goes from edge to edge, and a `hairline` parts the two.
- Nothing lies on a page but the cards on Home (`NeedCard`, and on the Mac the two switches with a picture), the panes of rows, the fields, a chart, and what floats. No cards in cards.
- Left: the search, three places (Home, Dictionary, Settings), everything that was said, and Record at the foot. Right: one page.
- On a page the words are above, and the sound of a dictation or a recording is at the foot, on the Mac in the dock. Where there is no sound, its place is not drawn.
- What asks for one thing at a time is one stage (`CalmStage` on the Mac): the first run, everything that can be tried, the lesson of the voice. What it is about stands in the middle, and the one button at the foot, in the same place on every page.
- Words begin `page-side` from the edge of the page and `page-top` from its top, and are read no wider than `page-most`.
- What belongs together stands close, and free room parts the rest. A `hairline` stands only between rows. On the Mac the rows of Settings and of the Dictionary that belong together lie on one pane. There are no other boxes.
- Everything stands on `grid`. What is pressed is `pill` high, a field is `field`, a row of Settings is at least `setting`.
- What is pressed is round at both ends. What floats and holds more than a line has corners of 20, a row of 12. A corner inside another one is as much smaller as the room between them, and what stands in a corner of the window is as far from its foot as from its side. What is pressed is at least 24 high and wide, also where its words are smaller, and better 28.
- Under 860 the list lies over the page. Write `inset-inline`, `start` and `end`, never left and right: Hebrew mirrors everything.

## Colour

- Nearly everything is `ink`, `secondary` or `caption` on `sheet` or `ground`, or on glass. Three greys say what is read first, second and last.
- On `well`, and on any row under the pointer, use `secondary` in place of `caption`: `caption` is too pale there.
- **Red means that the microphone is open.** `live` is red while it is, and at no other time. Only the dot in Record is red at rest, and the sun in the picture of a year, because they are the mark of Ramble. What deletes is `danger`, a brown red, in words and never as a warning light.
- Nothing in the window is green, blue or yellow. What went well has a tick, and what went wrong has a triangle, both in ink.
- Gold (`brand-tile-start` to `brand-tile-end`) is the app's own tile and stands nowhere in the interface.
- Every value has a light and a dark side and one for more contrast. Take the name and never the number.
- In the dark, what lies on top is lighter and has no shadow. Glass brings its own light.

## Type

- One typeface, **Onest**. Regular is for reading, and Medium for what is pressed or chosen. No bold (only the letters that a search found), no italics, no capitals for headings. Greek and Hebrew come from the system's own typeface at the same weight.
- Large is only for what the person says and for the sentence on Home: `w-sentence`, `w-title`, `w-words`. Everything the app says itself is small: `w-text`, `w-row`, `w-small`. There is little between the two.
- The shorter what was said is, the larger it stands: `w-words` up to 140 letters, then `w-long`.
- Times and counts stand in columns (`tabular-nums`).
- Sizes are in rem, so the words follow the size of text that the person chose.

## Words

- Say it as you would to a friend: short, plain, present. "Ramble types where your cursor is, in any app." "Pause music while I talk." "The text wasn’t pasted."
- Settings speak as the person: "Keep my dictations", "Show words while I talk". Everything else speaks to them.
- A button says what it does, in one or two words: Copy, Continue, Delete all. Never OK, Submit, Yes.
- Sentence case. No exclamation marks, no dashes for effect, no emoji, no jokes in what went wrong.
- Always these words: **dictation** (key held, words written), **recording** (kept with its sound), **dictionary**, **speech model**, **my voice**. Not take, clip, transcript, vocabulary, engine, profile.
- One thing has one name, on every screen and platform: **Only me** and **Everyone** (whose words are written; once "Voice Lock"), **Read my lips**, **Add my voice** and **Add my whisper** (not teach), **Dictation key**, **dictation window**, **Hide** and **hidden** (not cover), **Rewrite** and **Original** (not shape), **Bookmark** (not mark, flag or moment), **Delete** for what is gone for good (forget is only for devices), **in Ramble** (not in the list, not in History). An old name stays a word that the search in Settings finds.
- No words of our own that a new person can’t know. The reeds are what we call them here; on the screen they are lines.
- Say only what the tests show: "leaves out most of what others say", never "writes only you".
- When something is wrong, say what happened, then what helps, and give the button. Never a code, never a question of guilt.
- One sentence is one text for the translators, with places in it for what changes: never glue pieces together. There are 26 languages, and German is often a third longer.

## What moves

- The reeds move with the voice. A button goes down by one point, and one of glass answers by itself. What comes, comes within a quarter of a second, from 4 points below or from where it was pressed. What goes is gone in a fifth. The block on a tab slides to the next one. That is all.
- Nothing moves at rest: no pulse, no shimmer, no loop. The two pictures on Home move for three seconds: when they come, when their switch is pressed and when the pointer comes to them.
- With Reduce Motion everything is where it ends up, or fades. The reeds stand still.

## The first minutes

- Five short steps: hello, the microphone, the cursor, the first sentence, and the same in a whisper. Everything else is found where it lives: "Only me" and the lips on Home, the rest in Settings.
- They are played, not read. A scene asks for one thing, and its own words answer. No page lists features, and none only explains.
- One line says what to do. When a try brought no words, the same line says why and what helps. The next press stands in one place through all of it, with Skip under it.
- macOS is asked for a permission in the scene that needs it. What waits for the speech model comes later, and nobody watches a download.
- Words that nobody wanted go with the wind: they lift, fly off the way the line is read, and the others move together (`WindWords`). It is how "Only me" and the lips are shown, everywhere.
- Nobody is drawn there: no faces, no animals, no guests, and no grass but the small sign while the microphone is open.
- Whispering is no mode and has no switch. It is only shown.
- **Show me around** plays it again and changes nothing.

## Signs

- Two cuts from one hand: **Reed Line** for controls, **Reed Solid** for play, pause, a state, and everything at 16. See `Signs`.
- A sign has the colour of the words beside it. It has no tile, no circle and no colour of its own.
- A word is better than a sign. A sign stands alone only where everybody knows it: play, pause, close, search, three dots.
- The mark is the letter with its dot. It is never redrawn, never tilted, and stays as it is in Hebrew.

## For everybody

- Everything works with the keyboard alone, in the order it is read. The ring is ink and two points wide, on every control.
- With more contrast everything that has only a pale ground gets an edge (`ContrastEdge` on the Mac): fields, cards, tabs, words that can be changed.
- In a window that is not in front the names in the list step back to `secondary` on the Mac, as in its own apps.
- Every control has a name, and says what it is and how it stands. A round pill gets its name from `title`.
- Words have at least 4.5 to 1 on what they stand on. Lines that say "this can be changed" have 3 to 1.
- It is right in the dark, with more contrast, with large text, in Hebrew, in German, in the smallest window, and with 5,000 dictations in the list.

## Never

- A second window, a wizard, a tour of arrows and bubbles, a tooltip that teaches, a banner, a "New" badge, a dot that wants to be clicked.
- A dashboard: tiles of numbers, axes, rings, percentages of a goal.
- A page of words on glass, glass on glass, glass that is only there to be seen, a gradient behind text.
- Something that looks as if it can be pressed and cannot.
- A picture of a voice that nobody spoke. Only the two small ones on Home may show what their switch does: in ink, and without red.
- Faces, animals and other cartoons, and grass outside its one place. A picture is rarely needed: first try to say it in one line.
