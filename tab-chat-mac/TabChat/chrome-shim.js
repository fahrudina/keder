// Fake chrome.* for the shared panel.js, on top of the native bridge (Bridge.swift).
// Phase 1: storage and clipboard are real. Tabs, scripting and capture come in phases 2 and 3:
// until then they return no tab / reject, which panel.js already handles as "can't read this tab".
(() => {
  const native = (msg) => window.webkit.messageHandlers.tabchat.postMessage(msg);
  const noEvent = { addListener() {}, removeListener() {} };
  const notYet = async () => { throw new Error('Not available in the Mac app yet.'); };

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
      get: notYet,
      query: async () => [],
      captureVisibleTab: notYet,
      onActivated: noEvent,
      onUpdated: noEvent,
    },
    scripting: { executeScript: notYet },
    runtime: { onMessage: noEvent },
  };

  // Copy button: write through NSPasteboard, so it works whatever WebKit thinks of this origin.
  Object.defineProperty(navigator, 'clipboard', {
    configurable: true,
    value: { writeText: (text) => native({ op: 'clipboard.write', text: String(text) }) },
  });
})();
