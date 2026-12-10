// Version 0.1 set openPanelOnActionClick: true, and Chrome persists that setting across updates.
// While it's on, clicking the icon opens the side panel and onClicked below never fires. Turn it off.
chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: false }).catch(console.error);

// Capture shortcut: open panels decide whether it's for them (see panel.js). No panel open: nothing happens.
chrome.commands.onCommand.addListener((command, tab) => {
  if (command === 'capture') chrome.runtime.sendMessage({ type: 'capture', tabId: tab?.id }).catch(() => {});
});

// Toolbar icon: toggle a floating Tab Chat window on the page.
// Pages extensions can't touch (chrome://, Web Store, ...) fall back to the side panel.
chrome.action.onClicked.addListener(async (tab) => {
  if (!/^(https?|file):/.test(tab.url ?? '')) {
    chrome.sidePanel.open({ windowId: tab.windowId }); // no await before this: needs the click gesture
    return;
  }
  try {
    await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: toggleOverlay, args: [tab.id] });
  } catch {
    chrome.sidePanel.open({ windowId: tab.windowId }).catch(console.error);
  }
});

// Runs in the page. Adds (or removes) a draggable, resizable window that hosts panel.html in an iframe.
// Everything lives in a closed shadow root so the page's CSS can't touch it.
function toggleOverlay(tabId) {
  const existing = document.querySelector('[data-tab-chat]');
  if (existing) { existing.remove(); return; }

  const host = document.createElement('div');
  host.setAttribute('data-tab-chat', ''); // visibleText() skips this element
  const root = host.attachShadow({ mode: 'closed' });
  const W = 380, H = Math.min(620, innerHeight - 32);
  // A constructed stylesheet, not <style>: strict page CSPs (style-src) block inline <style> tags.
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`
      .win { position: fixed; z-index: 2147483647; top: 16px; left: ${Math.max(16, innerWidth - W - 16)}px;
             width: ${W}px; height: ${H}px; min-width: 280px; min-height: 44px; max-height: calc(100vh - 16px);
             display: flex; flex-direction: column; border-radius: 12px; overflow: hidden; resize: both;
             background: #fff; box-shadow: 0 12px 40px rgba(0,0,0,.28), 0 0 0 1px rgba(0,0,0,.12);
             font: 13px system-ui, -apple-system, sans-serif; color-scheme: light dark; }
      .bar { display: flex; align-items: center; gap: 4px; padding: 0 6px 0 12px; height: 34px; flex: none;
             background: #2b2d31; color: #f2f3f5; cursor: move; user-select: none; touch-action: none; }
      .bar b { flex: 1; font-weight: 600; }
      .bar button { all: unset; width: 26px; height: 26px; border-radius: 6px; display: grid; place-items: center;
                    cursor: pointer; font-size: 16px; line-height: 1; color: #c9cbd1; }
      .bar button:hover { background: rgba(255,255,255,.12); color: #fff; }
      .bar button:focus-visible { outline: 2px solid #f59e0b; }
      iframe { flex: 1; width: 100%; border: 0; display: block; }
      .win.min { height: 34px !important; min-height: 34px; resize: none; }
      .win.min iframe { display: none; }
      .win.dragging iframe { pointer-events: none; }
      @media (prefers-color-scheme: dark) { .win { background: #17181b; } }
  `);
  root.adoptedStyleSheets = [sheet];
  root.innerHTML = `
    <div class="win" role="dialog" aria-label="Tab Chat">
      <div class="bar">
        <b>Tab Chat</b>
        <button class="min-btn" title="Minimize" aria-label="Minimize">–</button>
        <button class="close-btn" title="Close" aria-label="Close">×</button>
      </div>
      <iframe allow="clipboard-write" title="Tab Chat"></iframe>
    </div>`;
  const win = root.querySelector('.win');
  // Sites like WhatsApp Web send Cross-Origin-Embedder-Policy: require-corp, which blocks frames that
  // don't opt in ("refused to connect"). A credentialless iframe is exempt from that rule.
  root.querySelector('iframe').credentialless = true;
  root.querySelector('iframe').src =chrome.runtime.getURL(`panel.html?tab=${tabId}`);
  root.querySelector('.close-btn').addEventListener('click', () => host.remove());
  root.querySelector('.min-btn').addEventListener('click', () => win.classList.toggle('min'));

  // Drag by the title bar; the iframe ignores the pointer meanwhile so it can't swallow moves.
  const bar = root.querySelector('.bar');
  bar.addEventListener('pointerdown', (e) => {
    if (e.target.closest('button')) return;
    const r = win.getBoundingClientRect(), dx = e.clientX - r.left, dy = e.clientY - r.top;
    bar.setPointerCapture(e.pointerId);
    win.classList.add('dragging');
    const move = (ev) => {
      win.style.left = `${Math.min(Math.max(ev.clientX - dx, 0), innerWidth - 60)}px`;
      win.style.top = `${Math.min(Math.max(ev.clientY - dy, 0), innerHeight - 34)}px`;
    };
    const up = () => { win.classList.remove('dragging'); bar.removeEventListener('pointermove', move); };
    bar.addEventListener('pointermove', move);
    bar.addEventListener('pointerup', up, { once: true });
  });
  document.documentElement.append(host); // <html>, not <body>: survives apps that replace <body>
}
