// What the page takes from docs/appcast.xml, the list that Ramble itself asks for updates.

const SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle";
/** Only the program itself comes from here, whatever the list says. */
const RELEASES = "https://github.com/mikwiseman/openramble/releases/download/";

/**
 * The newest early version and the normal one, each or neither of them, out of
 * the parsed list. scripts/update-appcast.py writes the newest of a kind first.
 */
export function versions(list) {
  const items = [...list.querySelectorAll("item")].map((item) => {
    const say = (name) => item.getElementsByTagNameNS(SPARKLE, name)[0]?.textContent.trim() ?? "";
    const file = item.querySelector("enclosure");
    return {
      channel: say("channel"),
      name: say("shortVersionString"),
      build: say("version"),
      system: say("minimumSystemVersion").replace(/\.0$/, ""),
      day: new Date(item.querySelector("pubDate")?.textContent ?? ""),
      address: file?.getAttribute("url") ?? "",
      bytes: Number(file?.getAttribute("length")),
      notes: item.querySelector("description")?.textContent ?? "",
    };
  }).filter((version) => version.address.startsWith(RELEASES));
  return {
    early: items.find((version) => version.channel === "early"),
    normal: items.find((version) => version.channel === ""),
  };
}

/** "Apple silicon · macOS 14 or newer · 31 MB · 29 December". A line ends only between two of them. */
export function facts(version) {
  return [
    version.channel ? "Apple silicon" : "",
    version.system && `macOS ${version.system} or newer`,
    version.bytes > 0 ? `${Math.round(version.bytes / 1e6)} MB` : "",
    Number.isNaN(version.day.getTime()) ? "" : version.day.toLocaleDateString("en-GB", { day: "numeric", month: "long" }),
  ].filter(Boolean).map((fact) => fact.replaceAll(" ", "\u00a0")).join(" · ");
}
