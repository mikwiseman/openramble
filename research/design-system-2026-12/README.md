# Bauspiel: the design system's sources

Bauspiel is OpenRamble's design language since 0.51.0. This folder holds the
page that describes it and the work that led to it.

## The page

`v2/` builds the design system page: scenes, icons, controls, type, colour,
shape, motion and marks.

    python3 v2/icons/make.py    # signs and tools: icons/svg, css/icons.css, parts/20-icons.html
    python3 v2/marks/make.py    # the mark: marks/svg, parts/70-marks.html
    python3 v2/build.py         # joins system.css, page.css, css/, parts/ and js/ into dist/index.html

`v2/shot.sh <file> <png> [width height scale]` photographs a page in headless
Chrome. `v2/tiles.py` photographs every part of the page for review.
`v2/type*.html` are the type trials.

## What the apps use

The apps do not read this folder. They read `design/`:

- `design/tokens.json` with `scripts/generate-tokens.py`: colours, radii, sizes and timings
- `design/icons/make.py`: the signs and tools, written into every app
- `design/marks/make.py`: the app icons and the menu bar and tray pictures
- `research/voice-2026-11/publish/cards/fonts/`: the Geologica cuts, which the apps used until Onest

`design/icons/make.py` is newer than `v2/icons/make.py`. Thirteen tools were
drawn again and the small sizes got their own drawings (see
`research/icons-2026-12/`), so the page still shows the tools as they were
before that.

## The rest

- `gen/`, `briefs/`: the ten first directions and the 27 Bauspiel scenario sheets, written as prompts for an image generator
- `review/`: the critics' reviews of the directions and of both rounds of the page
- `marks-v3/`: the candidates the mark was chosen from (`explore.py`, then `finalists.py`)

Pictures and built pages are not kept in the repository. `.gitignore` lists them.
