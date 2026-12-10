// Fake chrome.* for the shared panel.js, on top of the native bridge (Bridge.swift).
// The "tab" is the app you were using last (not Tab Chat): id = its process id, title = "Window — App".
// Screenshots and the ⌥⇧S region select are native too (Capture.swift).
(() => {
  const native = (msg) => window.webkit.messageHandlers.tabchat.postMessage(msg);
  const chromeOnly = async () => { throw new Error('Not available in the Mac app.'); };

  // Swift calls __tabChatEvent('activated' | 'updated', tab) when you switch apps or the window title changes,
  // and __tabChatEvent('message', { type: 'capture', tabId }) for ⌥⇧S, like sw.js does in the extension.
  const listeners = { activated: new Set(), updated: new Set(), message: new Set() };
  const event = (name) => ({ addListener: (f) => listeners[name].add(f), removeListener: (f) => listeners[name].delete(f) });
  window.__tabChatEvent = (name, tab) => {
    for (const f of listeners[name]) {
      if (name === 'activated') f({ tabId: tab.id, windowId: tab.windowId });
      else if (name === 'updated') f(tab.id, { title: tab.title }, tab);
      else f(tab); // a runtime message
    }
  };

  const current = () => native({ op: 'tabs.current' });

  window.chrome = {
    storage: {
      local: {
        // get(string | string[]) -> { key: value } for keys that exist, like Chrome.
        get: (keys) => native({ op: 'storage.get', keys: typeof keys === 'string' ? [keys] : keys }),
        set: (items) => native({ op: 'storage.set', items }),
        remove: (keys) => native({ op: 'storage.remove', keys: typeof keys === 'string' ? [keys] : keys }),
      },
    },
    tabs: {
      get: async () => (await current()) ?? Promise.reject(new Error('No app to read.')),
      query: async () => [await current()].filter(Boolean),
      captureVisibleTab: () => native({ op: 'capture' }), // JPEG data URL; the front window, or the screen after a drag
      onActivated: event('activated'),
      onUpdated: event('updated'),
    },
    scripting: {
      // panel.js reads the screen with executeScript({ func: visibleText }). Here that's the front window's
      // Accessibility text, as one frame. selectRegion is a native overlay over the whole screen.
      executeScript: async ({ func }) => {
        if (func?.name === 'visibleText') return [{ frameId: 0, result: await native({ op: 'screen.read' }) }];
        if (func?.name === 'selectRegion') return [{ frameId: 0, result: await native({ op: 'region.select' }) }];
        return chromeOnly();
      },
    },
    runtime: { onMessage: event('message') },
  };

  globalThis.TAB_CHAT_READ_ERROR = "I can't read this window.";

  // Copy button: write through NSPasteboard, so it works whatever WebKit thinks of this origin.
  Object.defineProperty(navigator, 'clipboard', {
    configurable: true,
    value: { writeText: (text) => native({ op: 'clipboard.write', text: String(text) }) },
  });

  // Mac-only setting, so it lives here and not in the shared panel.html. Saved as storage key
  // hideFromSharing; AppDelegate applies it to the window as soon as it changes.
  document.addEventListener('DOMContentLoaded', () => {
    const actions = document.querySelector('#settingsPanel .actions');
    if (!actions) return;
    actions.insertAdjacentHTML('beforebegin', `
      <label class="switch" style="margin-top:14px"><input type="checkbox" id="hideShare" role="switch"><span class="track" aria-hidden="true"></span>🙈 Hide from screen sharing</label>
      <p class="hint">Leaves this window out of screenshots, recordings and screen shares. Some apps on macOS 15 and later may still show it. Test before you rely on it.</p>`);
    const box = document.getElementById('hideShare');
    chrome.storage.local.get('hideFromSharing').then(({ hideFromSharing }) => { box.checked = Boolean(hideFromSharing); });
    box.addEventListener('change', () => chrome.storage.local.set({ hideFromSharing: box.checked }));
  });
})();
