# One icon family: the exploration

How the icon family of 0.51.0 was chosen. Nothing here ships: the drawings the
apps use are in `design/icons/make.py` and `design/marks/make.py`.

The choice was the disc as the mark and the block hand drawn again.

- `block2.py`, `blockkit.py`: the block hand, as it was and as it was redrawn
- `line.py`, `linekit.py`: the line hand, which lost
- `marks.py`: the candidate marks
- `family.py`, `sheet.py`: a mark and a hand put together as one family, for the critics
- `page.py`: the options page; `apps_page.py`: the page of photographs from the real builds
- `bench/`: sheets that compare drawings at true pixel size
- `port/`: checks of the mark's small sizes against `design/marks/make.py`
- `review/`: three critics' reviews (family, identity, pixels)

`shot.sh` photographs a page in headless Chrome. Pictures and built pages are
not kept in the repository. `.gitignore` lists them.
