// The sounds a person reads against. What they are and whose: sounds/SOURCES.md.

const LISTS = { song: ["song-1", "song-2"], cafe: ["cafe"], talk: ["talk-ru", "talk-en"] };
export const KINDS = Object.keys(LISTS);

/** Plays one kind over and over, until it is stopped. */
export function player(kind, volume = 1) {
  const list = LISTS[kind];
  const audio = new Audio();
  let turn = 0;
  const load = () => { audio.src = new URL(`./sounds/${list[turn % list.length]}.mp3`, import.meta.url).href; };
  audio.preload = "auto";
  audio.volume = volume;
  audio.loop = list.length === 1;
  audio.addEventListener("ended", () => { turn += 1; load(); audio.play(); });
  load();
  return {
    kind,
    play: () => audio.play(),
    pause: () => audio.pause(),
    isPlaying: () => !audio.paused && !audio.ended,
    /** Which file plays, and where in it: the same sound can then be found again. */
    place: () => ({ file: list[turn % list.length], at: Math.round(audio.currentTime * 100) / 100 }),
    volume: (value) => { if (value !== undefined) audio.volume = Math.min(1, Math.max(0, value)); return audio.volume; },
    stop() { audio.pause(); audio.removeAttribute("src"); audio.load(); },
  };
}
