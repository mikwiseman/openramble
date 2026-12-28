// Shared by the main window and the floating dictation panel.
(() => {
  const key = "rambleAppearance";
  const system = matchMedia("(prefers-color-scheme: dark)");
  const root = document.documentElement;
  const previewDark = new URLSearchParams(location.search).get("dark") === "1";
  function read() {
    try { return localStorage.getItem(key); } catch { return null; }
  }
  let choice = read();
  function apply() {
    if (choice !== "light" && choice !== "dark") choice = "system";
    const dark = previewDark || (choice === "system" ? system.matches : choice === "dark");
    root.classList.toggle("dark", dark);
    root.classList.toggle("light", !dark);
    const picker = document.getElementById("appearance");
    if (picker) picker.value = choice;
  }
  apply();
  system.addEventListener("change", apply);
  window.addEventListener("storage", event => {
    if (event.key === key || event.key === null) {
      choice = read();
      apply();
    }
  });
  document.addEventListener("DOMContentLoaded", () => {
    apply();
    document.getElementById("appearance")?.addEventListener("change", event => {
      choice = event.target.value;
      apply();
      try { localStorage.setItem(key, choice); } catch { /* Session only. */ }
    });
  });
})();
