// Where the window is and where it came from. Plain values and no page, as in
// WindowPage.swift on the Mac.
//
// A page is `{ name }`, with `ids` for what was said:
//
//   home, settings
//   dictionary  with `word` it opens at the word that is said so
//   said        one or more dictations and recordings, `ids`
//   live        the recording that runs, or what the last one left to say
//   voice       teaching the own voice
//   game        reading aloud against noise
//   year        the picture of a year
//   guide       how Ramble works
//   welcome     the first run

/** Pages that are opened to do one thing and then left. */
const PASSING = new Set(["voice", "game", "year", "guide", "welcome"]);

export const isPassing = (page) => PASSING.has(page.name);
/** What is chosen in the list. */
export const chosen = (page) => (page.name === "said" ? page.ids : []);
/** The one thing that is open, or nothing. */
export const open = (page) => (chosen(page).length === 1 ? page.ids[0] : null);
/** The page asks for all of the window: no list and no Record button. */
export const isAlone = (page) => page.name === "welcome";
/** The Record button is there, except where the microphone has another job. */
export const hasRecordButton = (page) => !["voice", "game", "welcome"].includes(page.name);
/** A recording that starts is shown at once, except over a page that has the microphone or sets Ramble up. */
export const yieldsToAStart = (page) => hasRecordButton(page);
/** One that ends opens by itself only where what was said is looked at. Whoever went on to Settings stays there. */
export const yieldsToAnEnd = (page) => ["home", "said", "live", "year"].includes(page.name);

function isSame(one, two) {
  if (one.name !== two.name || one.word !== two.word || chosen(one).length !== chosen(two).length) return false;
  const ids = new Set(chosen(two));
  return chosen(one).every((id) => ids.has(id));
}

/** Every step gives a new place, and the same one where nothing changes. */
export const start = { page: { name: "home" }, before: { name: "home" } };

export function go(place, page) {
  if (isSame(place.page, page)) return place;
  return { page, before: isPassing(place.page) ? place.before : place.page };
}

/** Back from a page that is there to do one thing. The others stay. */
export const leave = (place) => (isPassing(place.page) ? { ...place, page: place.before } : place);

/** What is gone from the library is gone from the sheet. `next` takes the place of the last of it. */
export function forget(place, gone, next = null) {
  const isGone = new Set(gone);
  const left = (page, then) => {
    const ids = chosen(page);
    const stay = ids.filter((id) => !isGone.has(id));
    if (stay.length === ids.length) return page;
    return stay.length ? { name: "said", ids: stay } : then ? { name: "said", ids: [then] } : { name: "home" };
  };
  const page = left(place.page, next);
  const before = left(place.before, null);
  return page === place.page && before === place.before ? place : { page, before };
}

/** What stands next to what goes: the one after it, or else the one before. */
export function neighbour(order, gone) {
  const isGone = new Set(gone);
  const last = order.findLastIndex((id) => isGone.has(id));
  if (last < 0) return null;
  const isLeft = (id) => !isGone.has(id);
  return order.slice(last + 1).find(isLeft) ?? order.slice(0, last).findLast(isLeft) ?? null;
}

/** Under this width the list lies over the page instead of beside it. */
export const NARROW = 860;

/**
 * How the window is laid out at a width. `isListHidden` is what the person
 * chose with the button, and null until they do: then the width decides.
 */
export function shape(width, isListHidden, page) {
  const isNarrow = width < NARROW;
  const showsList = !isAlone(page) && !(isListHidden ?? isNarrow);
  return { isNarrow, showsList, isListBeside: showsList && !isNarrow };
}
