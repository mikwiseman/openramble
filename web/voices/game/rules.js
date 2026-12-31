// The rules of the game: who joins in when, how loud they are, and what was
// heard of a page. Pure: loudness goes in as numbers, and no clock and no page.
//
// Loudness is in dB, a number for every FRAME of sound, as in loud.js.

import { decibels, FRAME, mean, percentile } from "../loud.js";

/** Who makes noise, in the order in which they join in. */
export const GUESTS = ["radio", "cafe", "neighbours", "band", "goose"];
/** So many pages are read before somebody else joins in. */
export const PAGES = 2;

/**
 * So much louder than everybody together is the voice that a person has in a
 * quiet room. They raise it by 8 to 10 dB against noise without knowing it.
 * Counted with real speech and these sounds, 300 pages each: whoever raises it
 * by 6 dB loses no page before the goose, and one in twenty to her. Whoever
 * doesn't raise it at all loses a quarter to the band and nearly all to her.
 */
export const UNDER = { radio: 14, cafe: 11, neighbours: 8, band: 5, goose: 2 };
/** The new one is heard over those who are there already. */
const OLD = 0.45;

/** Who makes noise at page `at`, from 0 on: nobody for the first PAGES pages. */
export const guestsAt = (at) => GUESTS.slice(0, Math.min(GUESTS.length, Math.floor(at / PAGES)));
/** The one that comes in right before page `at`, or null. */
export const comer = (at) => (at >= PAGES && at % PAGES === 0 ? guestsAt(at).at(-1) : null);

/** How loud each of `guests` is, for the same loudness of all together. */
export function shares(guests) {
  const raw = guests.map((_, turn) => (turn === guests.length - 1 ? 1 : OLD));
  const whole = Math.hypot(...raw);
  return Object.fromEntries(guests.map((guest, turn) => [guest, raw[turn] / whole]));
}

/** Loudness of several sounds at once. */
export const together = (...levels) => decibels(levels.reduce((sum, level) => sum + 10 ** (level / 10), 0));

/** So much must a frame stand over the noise to be a voice, in dB. In a room that is quiet, more. */
const ABOVE = 3;
const ABOVE_ROOM = 9;
/** Everybody reads at a pace of their own: letters in a second of voice. */
export const PACE = 14.5;
const PACES = [9, 24];
/** Between two words nobody is silent: such a gap is still speech, in seconds. Noise swallows whole words out of a voice, so there it may be longer. */
const GAP = { quiet: 0.3, loud: 0.8 };
/** So long nothing is said once a page was read. Who has just begun gets longer, because their pace isn't known. */
const OVER = { known: 1.1, fresh: 1.5 };
/** So long nothing is said and most of the page is missing: the noise was louder, or the person stopped. */
const GIVEN_UP = 2.6;
/** The part of a page that has to come through. */
export const ENOUGH = 0.6;

/** Follows a page while it is read. Feed it every frame, and it says how far the voice has come. */
export class Reader {
  heard = 0; // seconds of speech
  still = 0; // seconds since the last of it
  waited = 0; // seconds since the page came
  gap = GAP.quiet;
  over = []; // how far the voice stood over the noise, frame by frame

  /** `pace` is how fast this person reads, or null as long as nobody knows. */
  constructor(text, pace = null) {
    this.letters = text.length;
    this.words = text.split(/\s+/).filter(Boolean).length;
    this.pace = pace;
  }

  /** `level` is what the microphone hears, `noise` what it would hear without the person. Without guests that is the room. */
  feed(level, noise, isQuiet) {
    this.gap = isQuiet ? GAP.quiet : GAP.loud;
    this.waited += FRAME;
    const above = level - noise;
    if (above >= (isQuiet ? ABOVE_ROOM : ABOVE)) {
      this.heard += FRAME + (this.heard && this.still <= this.gap ? this.still : 0);
      this.still = 0;
      // The part of the loudness that is the voice alone.
      this.over.push(decibels(Math.max(1e-12, 10 ** (level / 10) - 10 ** (noise / 10))) - noise);
    } else this.still += FRAME;
  }

  get isVoice() { return this.heard > 0 && this.still <= GAP.quiet; }
  /** The part of the page that has come through, 0...1. */
  get part() { return Math.min(1, (this.heard * (this.pace ?? PACE)) / this.letters); }
  /** So many of its words are ink. The last one waits until the page is over. */
  get inked() { return Math.min(this.words - 1, Math.floor(this.part * this.words + 0.35)); }

  /** null while it is read, then "through" or "lost". */
  get verdict() {
    if (this.heard < 0.4) return null;
    if (this.part >= ENOUGH && this.still >= (this.pace ? OVER.known : OVER.fresh)) return "through";
    return this.still >= GIVEN_UP ? this.judged : null;
  }
  /** What it is when the person says that they have read it. */
  get judged() { return this.part >= ENOUGH ? "through" : "lost"; }

  /** How far the voice stood over the noise, 0...1: this is how tall its reed grows. */
  get height() { return this.over.length ? Math.min(1, Math.max(0.12, (mean(this.over) + 2) / 26)) : 0.12; }
  /** The pace of whoever read this page whole. */
  get read() { return Math.min(PACES[1], Math.max(PACES[0], this.letters / this.heard)); }
}

/**
 * How loud the guests have to play. `heard` is what the microphone heard while
 * they played with `volume` and nobody spoke, `room` what it hears without
 * them, `voice` the person in quiet. Gives the volume, 0...1, and whether the
 * computer can be that loud; `isThere` is false when nothing of them arrives.
 */
export function tune({ heard, room, voice, volume, under }) {
  const isThere = heard >= room + 4;
  if (!isThere) return { isThere, volume: Math.min(1, volume * 2.5), isEnough: false };
  const alone = decibels(Math.max(1e-12, 10 ** (heard / 10) - 10 ** (room / 10)));
  // Never quieter than what can be told from the room.
  const wanted = Math.max(voice - under, room + 7);
  const next = volume * 10 ** (Math.max(-14, Math.min(14, wanted - alone)) / 20);
  return { isThere, volume: Math.min(1, Math.max(0.01, next)), isEnough: next <= 1.6 };
}

/**
 * What the microphone would hear now without the person: the guests as loud as
 * they play, over `way` (from the loudspeaker to the microphone, in dB), and
 * the room. Sound arrives late, by a wireless loudspeaker even more, so the
 * loudest of the last moments counts.
 */
export const expected = (played, way, room) => together(Math.max(...played) + way, room);

/** The guests are gone, although they should play: `heard` and `expected` over the last second. */
export const areGone = ({ heard, wanted, room }) => wanted > room + 6 && percentile(heard, 0.5) < wanted - 12;

/** The result of a game: `lines` holds { verdict, height } for every page that was read. */
export function result(lines) {
  const through = lines.filter((line) => line.verdict === "through").length;
  // Beaten is who made noise while a page came through.
  const beaten = GUESTS.filter((guest, turn) => lines.slice((turn + 1) * PAGES, (turn + 2) * PAGES).some((line) => line.verdict === "through"));
  return { through, of: lines.length, beaten };
}
