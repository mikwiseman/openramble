// The way to the server: the one file of the app that asks it for anything.
// It sends to the address the page came from and nowhere else.

const API = new URL("./api/", document.baseURI);

/** The server said no, and saying it again will not help. */
export class Refused extends Error {}

async function ask(code, path, init = {}) {
  const answer = await fetch(new URL(path, API), { ...init, headers: { ...init.headers, Authorization: `Bearer ${code}` }, cache: "no-store" });
  if (answer.ok) return answer.json();
  const error = new (answer.status >= 400 && answer.status < 500 && answer.status !== 429 && answer.status !== 408 ? Refused : Error)(`${path}: ${answer.status}`);
  throw Object.assign(error, { status: answer.status });
}

export const me = (code) => ask(code, "me");
export const sign = (code, signed) => ask(code, "signed", { method: "PUT", body: JSON.stringify(signed) });
export const deleteAll = (code) => ask(code, "me", { method: "DELETE" });

async function sum(blob) {
  const bytes = new Uint8Array(await crypto.subtle.digest("SHA-256", await blob.arrayBuffer()));
  return [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** Sends a take: first its sound, then what it is. The server has it when this comes back. */
export async function send(code, take, sound) {
  const sha256 = await sum(sound);
  const answer = await ask(code, `takes/${take.id}.wav`, { method: "PUT", body: sound });
  if (answer.sha256 !== sha256) throw new Error("the sound was damaged on its way");
  await ask(code, `takes/${take.id}.json`, { method: "PUT", body: JSON.stringify({ ...take, state: undefined, sha256 }) });
}
