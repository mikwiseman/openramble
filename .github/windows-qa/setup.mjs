import { readFileSync, readdirSync, existsSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import assert from 'node:assert/strict';
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
async function until(blurb, check, timeout = 15000) {
  const deadline = Date.now() + timeout;
  do {
    const result = await check();
    if (result) return result;
    await delay(150);
  } while (Date.now() < deadline);
  throw Error(`Timed out waiting for ${blurb}`);
}
const socketUrl = await until('settings WebView', async () => {
  try {
    const pages = await (await fetch('http://127.0.0.1:9227/json/list')).json();
    return pages.find(page => page.title === 'OpenRamble' && !page.url.endsWith('/take.html'))?.webSocketDebuggerUrl;
  } catch { return null; }
});
const ws = new WebSocket(socketUrl);
await new Promise((resolve, reject) => {
  ws.addEventListener('open', resolve, { once: true });
  ws.addEventListener('error', reject, { once: true });
});
const pending = new Map();
const webErrors = [];
let next = 1;
ws.addEventListener('message', ({ data }) => {
  const message = JSON.parse(data);
  if (message.id && pending.has(message.id)) {
    const { resolve, reject } = pending.get(message.id);
    pending.delete(message.id);
    if (message.error) reject(Error(message.error.message));
    else resolve(message.result);
  }
  if (message.method === 'Runtime.exceptionThrown') webErrors.push(message.params.exceptionDetails.text);
  if (message.method === 'Log.entryAdded' && message.params.entry.level === 'error') webErrors.push(message.params.entry.text);
});
function call(method, params = {}) {
  return new Promise((resolve, reject) => {
    const id = next++;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function evaluate(expression) {
  const response = await call('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
  if (response.exceptionDetails) throw Error(response.exceptionDetails.exception?.description ?? response.exceptionDetails.text);
  return response.result.value;
}
async function shot(name) {
  const image = await call('Page.captureScreenshot', { format: 'png' });
  writeFileSync(join(process.env.RUNNER_TEMP, `openramble-${name}.png`), Buffer.from(image.data, 'base64'));
}
const folder = join(process.env.OPENRAMBLE_SUPPORT_ROOT, 'Models', 'openramble-voice-v3-gguf');
try {
  await call('Runtime.enable');
  await call('Log.enable');
  const initial = await evaluate('window.__TAURI__.core.invoke("model_report")');
  assert.equal(initial.ready, false);
  assert.equal(initial.problem, false);
  assert.equal(initial.downloadBytes, 740_363_104);
  await shot('windows-onboarding');

  await evaluate('document.getElementById("wizard-next").click()');
  const progressExpression = 'Number(document.getElementById("setup-progress").getAttribute("aria-valuenow"))';
  const progress = await until('a visible partial download', async () => {
    const value = await evaluate(progressExpression);
    return value > 0 && value < 100 && value;
  });
  console.log(`Windows UI displayed ${progress}% download progress.`);
  await evaluate('document.getElementById("setup-cancel").click()');
  await until('download button restored after cancellation', async () => evaluate('!document.getElementById("setup-model-actions").hidden'));
  assert.ok(!existsSync(folder) || !readdirSync(folder).some(name => name.startsWith('.staging-')));
  await shot('windows-cancelled-download');
  await evaluate('document.getElementById("setup-install").click()');
  await until('the installed voice model', async () => (await evaluate('window.__TAURI__.core.invoke("model_report")')).ready, 120000);
  const installed = join(folder, '08b5323757a4626772606265d04564639a031084', 'openramble-voice-v3-gguf', 'parakeet-ultra-Q8_0.gguf');
  const digest = createHash('sha256').update(readFileSync(installed)).digest('hex');
  assert.equal(digest, 'c03c207ba30135732e8803715f83fa72142a649637962b540981728ed6ab5bba');
  await shot('windows-model-ready');
  assert.deepEqual(webErrors, []);
  console.log('Windows WebView showed size, progress and cancellation, cleaned staging, and verified the retry. Console errors: 0.');
} finally {
  ws.close();
}
