// Macro Maker Bridge — connects the Macro Maker Mac app to this browser over a
// local WebSocket and sends REAL (trusted) clicks and keystrokes into a tab,
// even while another tab is in front.
//
// Why this exists: a page only receives events as "trusted" when the browser
// itself produces them. JavaScript dispatchEvent() always yields isTrusted:false,
// which sites (and every canvas/WebGL game) ignore. chrome.debugger is the one
// supported way to inject genuine input into a tab that is NOT in front, without
// stealing the foreground.

const PORT = 47911;
const WS_URL = `ws://127.0.0.1:${PORT}`;

let socket = null;
let keepAliveTimer = null;
const attached = new Set();

function log(...args) { console.log('[MacroMakerBridge]', ...args); }

function connect() {
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) return;
  socket = new WebSocket(WS_URL);

  socket.onopen = () => {
    log('connected');
    socket.send(JSON.stringify({ type: 'hello', version: chrome.runtime.getManifest().version }));
    if (keepAliveTimer) clearInterval(keepAliveTimer);
    // Chrome suspends an MV3 service worker after ~30s without activity.
    // A WebSocket message inside that window keeps it alive (Chrome 116+).
    keepAliveTimer = setInterval(() => {
      if (socket && socket.readyState === WebSocket.OPEN) {
        socket.send(JSON.stringify({ type: 'ping' }));
      } else {
        clearInterval(keepAliveTimer);
        keepAliveTimer = null;
      }
    }, 20000);
  };

  socket.onclose = () => {
    log('closed');
    socket = null;
    // Macro Maker may have restarted (or the app opened after the browser) — come back
    // quickly rather than waiting for the next beat.
    setTimeout(connect, 1000);
  };

  socket.onmessage = (event) => {
    let msg;
    try { msg = JSON.parse(event.data); } catch { return; }
    if (msg.cmd) handle(msg);
  };

  socket.onerror = () => { /* onclose follows */ };
}

function reply(id, payload) {
  if (!socket || socket.readyState !== WebSocket.OPEN) return;
  socket.send(JSON.stringify({ id, ...payload }));
}

async function ensureAttached(tabId) {
  if (attached.has(tabId)) return;
  try {
    await chrome.debugger.attach({ tabId }, '1.3');
  } catch (e) {
    const text = String(e && e.message || e);
    if (!text.includes('already attached')) throw e;
  }
  attached.add(tabId);
  // A tab that is not in front has document.visibilityState === "hidden" and its
  // requestAnimationFrame loop is frozen (measured: 0 frames/s). Focus emulation
  // makes the page believe it is visible WITHOUT bringing the tab to the front,
  // so a game loop keeps running while the user watches another tab.
  await chrome.debugger.sendCommand({ tabId }, 'Emulation.setFocusEmulationEnabled', { enabled: true });
}

async function handle(msg) {
  const { id, cmd } = msg;
  try {
    switch (cmd) {
      case 'tabs': {
        const tabs = await chrome.tabs.query({});
        reply(id, { ok: true, tabs: tabs.map(t => ({
          tabId: t.id, url: t.url || '', title: t.title || '', active: !!t.active, windowId: t.windowId
        })) });
        break;
      }
      case 'attach': {
        await ensureAttached(msg.tabId);
        reply(id, { ok: true });
        break;
      }
      case 'detach': {
        try { await chrome.debugger.detach({ tabId: msg.tabId }); } catch {}
        attached.delete(msg.tabId);
        reply(id, { ok: true });
        break;
      }
      case 'click': {
        await ensureAttached(msg.tabId);
        await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.dispatchMouseEvent', {
          type: 'mouseMoved', x: msg.x, y: msg.y, button: 'none', buttons: 0
        });
        await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.dispatchMouseEvent', {
          type: 'mousePressed', x: msg.x, y: msg.y,
          button: msg.button || 'left', buttons: buttonsFor(msg.button), clickCount: 1
        });
        await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.dispatchMouseEvent', {
          type: 'mouseReleased', x: msg.x, y: msg.y,
          button: msg.button || 'left', buttons: 0, clickCount: 1
        });
        reply(id, { ok: true });
        break;
      }
      case 'key': {
        await ensureAttached(msg.tabId);
        const modifiers = msg.modifiers || 0;
        const base = { modifiers, windowsVirtualKeyCode: msg.virtualKeyCode || 0, code: msg.code || '', key: msg.key || '' };
        const types = msg.down === false ? ['keyUp'] : (msg.down === true ? ['keyDown'] : ['keyDown', 'keyUp']);
        for (const type of types) {
          await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.dispatchKeyEvent', Object.assign({ type }, base));
        }
        reply(id, { ok: true });
        break;
      }
      case 'text': {
        await ensureAttached(msg.tabId);
        await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.insertText', { text: msg.text });
        reply(id, { ok: true });
        break;
      }
      case 'locate': {
        // Resolve an element to the centre of its box so a TRUSTED mouse click can be aimed at it.
        await ensureAttached(msg.tabId);
        const expr = msg.kind === 'xpath'
          ? `(() => { const el = document.evaluate(${JSON.stringify(msg.value)}, document, null, XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue; return el ? boxOf(el) : null; })()`
          : `(() => {
              function boxOf(el) { if (!el) return null; const r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, w: r.width, h: r.height, tag: el.tagName.toLowerCase(), text: String(el.innerText || el.value || el.getAttribute('aria-label') || '').trim().slice(0, 40) }; }
              const el = document.querySelector(${JSON.stringify(msg.value)});
              return el ? boxOf(el) : null;
            })()`;
        const r = await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Runtime.evaluate', {
          expression: expr, returnByValue: true, awaitPromise: true
        });
        if (r.exceptionDetails) { reply(id, { ok: false, error: String(r.exceptionDetails.text || 'selector error') }); break; }
        const box = r.result && r.result.value;
        if (!box) { reply(id, { ok: false, error: 'not-found' }); break; }
        reply(id, { ok: true, box });
        break;
      }
      case 'geometry': {
        await ensureAttached(msg.tabId);
        const expr = `JSON.stringify({
          screenOriginX: window.screenX + (window.outerWidth - window.innerWidth) / 2,
          screenOriginY: window.screenY + (window.outerHeight - window.innerHeight),
          dpr: window.devicePixelRatio || 1
        })`;
        const r = await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Runtime.evaluate', {
          expression: expr, returnByValue: true
        });
        let geo = { screenOriginX: 0, screenOriginY: 0, dpr: 1 };
        try { geo = JSON.parse(r.result.value); } catch {}
        reply(id, Object.assign({ ok: true }, geo));
        break;
      }
      case 'mouseDown':
      case 'mouseUp': {
        await ensureAttached(msg.tabId);
        await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.dispatchMouseEvent', {
          type: cmd === 'mouseDown' ? 'mousePressed' : 'mouseReleased',
          x: msg.x, y: msg.y, button: msg.button || 'left',
          buttons: cmd === 'mouseDown' ? buttonsFor(msg.button) : 0, clickCount: 1
        });
        reply(id, { ok: true });
        break;
      }
      case 'probe': {
        // Read a value back out of the tab, so Macro Maker can report what the page saw
        // instead of claiming a click that never arrived.
        await ensureAttached(msg.tabId);
        const r = await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Runtime.evaluate', {
          expression: msg.expression, returnByValue: true, awaitPromise: true
        });
        if (r.exceptionDetails) { reply(id, { ok: false, error: String(r.exceptionDetails.text || 'evaluate failed') }); break; }
        reply(id, { ok: true, value: r.result ? r.result.value : null });
        break;
      }
      case 'scroll': {
        await ensureAttached(msg.tabId);
        await chrome.debugger.sendCommand({ tabId: msg.tabId }, 'Input.dispatchMouseEvent', {
          type: 'mouseWheel', x: msg.x, y: msg.y, deltaX: msg.deltaX || 0, deltaY: msg.deltaY || 0
        });
        reply(id, { ok: true });
        break;
      }
      default:
        reply(id, { ok: false, error: 'unknown cmd ' + cmd });
    }
  } catch (e) {
    reply(id, { ok: false, error: String(e && e.message || e) });
  }
}

function buttonsFor(button) {
  switch (button) {
    case 'right': return 2;
    case 'middle': return 4;
    default: return 1;
  }
}

// Detach cleanly when a tab closes.
chrome.tabs.onRemoved.addListener((tabId) => { attached.delete(tabId); });
chrome.debugger.onDetach.addListener((source) => { if (source.tabId) attached.delete(source.tabId); });

// Reconnect whenever the worker wakes.
connect();
setInterval(connect, 15000);

// MV3 suspends a service worker after ~30s with no events — a setInterval inside it does
// NOT wake it. chrome.alarms is the only reliable waker, so schedule one that reconnects.
chrome.alarms.create('reconnect', { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener(() => connect());
chrome.runtime.onStartup.addListener(() => connect());
chrome.runtime.onInstalled.addListener(() => connect());
// The toolbar button wakes the worker immediately (the "click the icon" step in Setup).
chrome.action.onClicked.addListener(() => { connect(); });
