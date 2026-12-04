import { existsSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';

const output = process.env.OPENRAMBLE_QA_EVIDENCE;
const models = join(process.env.OPENRAMBLE_SUPPORT_ROOT, 'Models');
const evidence = {};
const consoleErrors = [];

async function waitFor(read, accept, limit) {
  const until = Date.now() + limit;
  let value;
  do {
    value = await read();
    if (accept(value)) return value;
    await sleep(100);
  } while (Date.now() < until);
  return value;
}

function files(directory, prefix = '') {
  if (!existsSync(directory)) return [];
  return readdirSync(directory, { withFileTypes: true }).flatMap(entry => {
    const relative = join(prefix, entry.name);
    const absolute = join(directory, entry.name);
    try {
      return entry.isDirectory() ? files(absolute, relative) : [{ relative, bytes: statSync(absolute).size }];
    } catch {
      return [];
    }
  });
}

let socket;
try {
  const page = await waitFor(async () => {
    try {
      const targets = await fetch('http://127.0.0.1:9222/json/list').then(response => response.json());
      evidence.targets = targets.map(({type, title, url}) => ({type, title, url}));
      return targets.find(entry => entry.type === 'page' && !entry.url.includes('take.html'));
    } catch (error) {
      evidence.endpoint = error.cause?.code ?? error.message;
      return undefined;
    }
  }, Boolean, 12000);
  if (!page) throw new Error('The WebView2 inspection port returned no settings page.');
  socket = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.addEventListener('open', resolve, { once: true });
    socket.addEventListener('error', reject, { once: true });
  });
  let nextId = 0;
  const pending = new Map();
  socket.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id) {
      pending.get(message.id)?.(message);
    } else if (message.method === 'Runtime.exceptionThrown') {
      const details = message.params.exceptionDetails;
      consoleErrors.push(details.exception?.description ?? details.text);
    } else if (message.method === 'Log.entryAdded' && message.params.entry.level === 'error') {
      consoleErrors.push(message.params.entry.text);
    }
  });

  async function send(method, params = {}) {
    const id = ++nextId;
    const result = new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        pending.delete(id);
        reject(new Error('WebView command timed out: ' + method));
      }, 8000);
      pending.set(id, message => {
        clearTimeout(timeout);
        pending.delete(id);
        if (message.error) reject(new Error(message.error.message));
        else resolve(message.result);
      });
    });
    socket.send(JSON.stringify({ id, method, params }));
    return result;
  }

  async function evaluate(expression) {
    const response = await send('Runtime.evaluate', { expression, returnByValue: true });
    if (response.exceptionDetails) throw new Error(response.exceptionDetails.exception?.description);
    return response.result.value;
  }

  async function snapshot(name) {
    const { data } = await send('Page.captureScreenshot', { format: 'png' });
    writeFileSync(join(output, name + '.png'), Buffer.from(data, 'base64'));
  }

  async function click(id) {
    const point = await evaluate('(() => { const el = document.getElementById(' + JSON.stringify(id) + '); ' +
      'el.scrollIntoView({block: "center"}); const r = el.getBoundingClientRect(); ' +
      'return {x:r.x+r.width/2, y:r.y+r.height/2}; })()');
    for (const type of ['mousePressed', 'mouseReleased']) {
      await send('Input.dispatchMouseEvent', { type, ...point, button: 'left', clickCount: 1 });
    }
  }

  function status() {
    return evaluate('(() => {' +
      'const e = id => document.getElementById(id); ' +
      'const visible = id => e(id)?.getClientRects().length > 0; ' +
      'const text = id => e(id)?.textContent.trim(); ' +
      'const prefix = visible("view-onboarding") ? "setup-" : ""; ' +
      'return {welcome:visible("step-welcome"), button:text("wizard-next"), ' +
      'detail:text(prefix+"model-detail"), size:text(prefix+"size"), ' +
      'fault:!e(prefix ? "setup-model-need" : "model-need")?.hidden, ' +
      'progress:visible(prefix+"progress-row"), progressText:text(prefix+"progress-text"), ' +
      'installButton:visible(prefix+"install") ? prefix+"install" : null, ' +
      'cancel:visible(prefix+"cancel") ? prefix+"cancel" : null }; })()');
  }

  await send('Runtime.enable');
  await send('Log.enable');
  evidence.fresh = await waitFor(status, model => /MB|GB/i.test(model.size), 12000);
  evidence.freshFiles = files(models);
  await snapshot('03-first-run');
  await click(evidence.fresh.welcome ? 'wizard-next' : evidence.fresh.installButton);
  const partial = await waitFor(() => files(models), paths => paths.some(p => p.bytes > 65536), 15000);
  evidence.partial = { state: await status(), files: partial };
  await snapshot('04-downloading');
  const cancel = evidence.partial.state.cancel;
  if (cancel) {
    await click(cancel);
    evidence.canceled = await waitFor(status, value => !value.progress, 11000);
    evidence.canceledFiles = files(models);
    await snapshot('05-canceled');
  }

  let retry = await status();
  if (!retry.installButton) {
    await send('Page.reload');
    retry = await waitFor(status, value => value.welcome || value.installButton, 10000);
  }
  if (retry.welcome || retry.installButton) {
    await click(retry.welcome ? 'wizard-next' : retry.installButton);
  }
  evidence.installedFiles = await waitFor(() => files(models), paths => paths.some(p => p.relative.endsWith('.ready.json')), 135000);
  evidence.completed = await waitFor(status, value => /is ready/i.test(value.detail), 10000);
  await snapshot('06-finished');
} catch (error) {
  evidence.diagnostic = error.stack;
  process.exitCode = 1;
} finally {
  socket?.close();
  evidence.consoleErrors = [...new Set(consoleErrors)];
  writeFileSync(join(output, 'model.json'), JSON.stringify(evidence, null, 2));
}
