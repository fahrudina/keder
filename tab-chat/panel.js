const $ = (id) => document.getElementById(id);
let page = null;      // { title, url, text } of the tab being discussed
let messages = [];    // API history; Anthropic assistant content kept verbatim (thinking blocks must be echoed back)
let busy = false;

// Tiny markdown -> HTML. Escapes everything first, so page/model text can't inject markup.
// ponytail: covers bold/italic/code/headings/lists only; swap in a real parser + sanitizer if replies need tables/links.
function renderMarkdown(md) {
  const esc = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  const inline = (t) => esc(t)
    .replace(/`([^`]+)`/g, '<code>$1</code>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>');
  const out = [];
  let list = null, para = [];
  const flushPara = () => { if (para.length) out.push(`<p>${para.map(inline).join('<br>')}</p>`); para = []; };
  const flushList = () => { if (list) out.push(`<${list.tag}>${list.items.map((i) => `<li>${inline(i)}</li>`).join('')}</${list.tag}>`); list = null; };
  const parts = md.split(/```[^\n]*\n?/);
  parts.forEach((chunk, i) => {
    if (i % 2) { flushPara(); flushList(); out.push(`<pre><code>${esc(chunk.replace(/\n$/, ''))}</code></pre>`); return; }
    for (const line of chunk.split('\n')) {
      let m;
      if (!line.trim()) { flushPara(); flushList(); }
      else if ((m = line.match(/^#{1,6}\s+(.*)/))) { flushPara(); flushList(); out.push(`<h3>${inline(m[1])}</h3>`); }
      else if ((m = line.match(/^\s*(?:[-*•]|(\d+)[.)])\s+(.*)/))) {
        flushPara();
        const tag = m[1] ? 'ol' : 'ul';
        if (list?.tag !== tag) { flushList(); list = { tag, items: [] }; }
        list.items.push(m[2]);
      } else { flushList(); para.push(line); }
    }
  });
  flushPara(); flushList();
  return out.join('');
}

function scrollDown() { $('log').scrollTop = $('log').scrollHeight; }

function showEmpty() {
  $('log').replaceChildren($('empty').content.cloneNode(true));
  for (const chip of $('log').querySelectorAll('.chip')) chip.addEventListener('click', () => { const t = chip.textContent.replace(/^⚡\s*/, ''); ask(t, 'fast' in chip.dataset, t, true); });
}

function addUser(text) {
  $('log').querySelector('.empty')?.remove();
  const div = document.createElement('div');
  div.className = 'msg user';
  div.append(text);
  $('log').append(div);
  scrollDown();
  return div;
}

function addPending() {
  const div = document.createElement('div');
  div.className = 'msg assistant';
  div.innerHTML = '<div class="typing" aria-label="Thinking"><span></span><span></span><span></span></div>';
  $('log').append(div);
  scrollDown();
  return div;
}

function toolButton(parent, label, onClick) {
  let tools = parent.querySelector('.tools');
  if (!tools) { tools = document.createElement('div'); tools.className = 'tools'; parent.append(tools); }
  const b = document.createElement('button');
  b.type = 'button';
  b.textContent = label;
  b.addEventListener('click', () => onClick(b));
  tools.append(b);
}

function fillAnswer(div, text) {
  div.innerHTML = `<div class="body">${renderMarkdown(text)}</div>`;
  toolButton(div, 'Copy', async (b) => {
    await navigator.clipboard.writeText(text);
    b.textContent = 'Copied';
    setTimeout(() => (b.textContent = 'Copy'), 1500);
  });
}

function fillError(div, text, retry) {
  div.className = 'msg error';
  div.textContent = text;
  if (retry) toolButton(div, 'Try again', retry);
  if (/api key|auth|credit|401|402/i.test(text)) toolButton(div, 'Open settings', () => openSettings(true));
}

function showError(text) { $('log').querySelector('.empty')?.remove(); fillError(addPending(), text); }

// Runs inside each frame of the tab: returns only what a person can see right now.
// Text must be in the viewport, rendered, not transparent, and not under a visible layer.
// Also reads form values, CSS-generated text (::before/::after) and image alt text.
function visibleText() {
  const W = innerWidth, H = innerHeight;
  if (!document.body || W * H < 100 * 100) return ''; // tiny frames: tracking pixels, widgets
  const SKIP = new Set(['script', 'style', 'noscript', 'template', 'head']);
  const REPLACED = new Set(['img', 'canvas', 'video', 'iframe', 'embed', 'object', 'input', 'textarea', 'select', 'svg', 'picture']);
  const TEXT_INPUTS = new Set(['', 'text', 'search', 'email', 'url', 'tel', 'number']);
  const BUTTON_INPUTS = new Set(['submit', 'button', 'reset']);

  // Alpha channel of a computed color: "rgba(0, 0, 0, 0)", "rgb(1 2 3 / 0.5)", "transparent".
  const alpha = (c) => {
    if (c === 'transparent') return 0;
    const n = c.match(/[\d.]+%?/g);
    return n && n.length >= 4 ? parseFloat(n[3]) / (n[3].endsWith('%') ? 100 : 1) : 1;
  };
  const cache = (fn) => { const m = new Map(); return (el) => (m.has(el) ? m.get(el) : (m.set(el, fn(el)), m.get(el))); };

  // Gradient text paints transparent glyphs through background-clip: text, so it's still visible.
  const clipsText = (el) => {
    for (let a = el, i = 0; a && i < 5; a = a.parentElement, i++) {
      const cs = getComputedStyle(a);
      if (cs.backgroundClip === 'text' || cs.webkitBackgroundClip === 'text') return true;
    }
    return false;
  };
  // Rendered, not visibility:hidden, no opacity:0 ancestor, and glyphs not transparent.
  const shown = cache((el) =>
    el.checkVisibility({ opacityProperty: true, visibilityProperty: true }) &&
    (alpha(getComputedStyle(el).webkitTextFillColor) > 0 || clipsText(el)));

  // A layer you can see through: near-transparent background, no image, no blur, not media/controls.
  const seeThrough = cache((e) => {
    if (e.hasAttribute('data-tab-chat')) return true; // our own floating window: read what's under it
    const cs = getComputedStyle(e);
    return parseFloat(cs.opacity) < 0.1 ||
      (alpha(cs.backgroundColor) < 0.1 && cs.backgroundImage === 'none' &&
       cs.backdropFilter === 'none' && !REPLACED.has(e.localName));
  });

  // Is el the first thing you'd see at (x, y)? Walk the layers top-down, skipping see-through ones.
  const visibleAt = (el, x, y) => {
    for (const e of el.getRootNode().elementsFromPoint(x, y)) {
      if (e === el || el.contains(e) || e.contains(el)) return true;
      if (!seeThrough(e)) return false;
    }
    return false;
  };

  // Center of the first box that overlaps the viewport, or null.
  const onScreen = (rects) => {
    const r = [...rects].find((r) => r.width && r.height && r.bottom > 0 && r.right > 0 && r.top < H && r.left < W);
    return r && [Math.min(Math.max(r.left + r.width / 2, 0), W - 1), Math.min(Math.max(r.top + r.height / 2, 0), H - 1)];
  };
  const elementVisible = (el) => {
    const p = onScreen(el.getClientRects());
    return p && shown(el) && visibleAt(el, ...p);
  };

  const blockOf = cache((el) => {
    while (el.parentElement && getComputedStyle(el).display.startsWith('inline')) el = el.parentElement;
    return el;
  });
  let out = '', lastBlock = null;
  const emit = (t, el) => {
    const block = blockOf(el);
    out += (lastBlock && block !== lastBlock ? '\n' : out ? ' ' : '') + t;
    lastBlock = block;
  };

  // Countdown/clock text ("00:45", "Sisa waktu 01:02:33", "Time left: 5:00") isn't page content.
  // ponytail: a clock with at most 3 other words counts as a timer; a timer worded without a clock (e.g. "45 seconds") still gets through.
  const CLOCK = /\b\d{1,2}(?::\d{2}){1,2}\b/;
  const isTimer = (t) => CLOCK.test(t) && t.replace(CLOCK, '').split(/\s+/).filter(Boolean).length <= 3;

  const range = document.createRange();
  const addText = (n) => {
    const t = n.nodeValue.replace(/\s+/g, ' ').trim();
    const el = n.parentElement;
    if (!t || !el || isTimer(t) || !shown(el)) return;
    range.selectNodeContents(n);
    const p = onScreen(range.getClientRects());
    if (p && visibleAt(el, ...p)) emit(t, el);
  };

  // ::before / ::after text. Skips icon-font glyphs (private-use characters) and counters.
  const addPseudo = (el, which) => {
    const cs = getComputedStyle(el, which);
    if (cs.content === 'none' || cs.content === 'normal' || cs.display === 'none' || alpha(cs.color) === 0) return;
    const t = [...cs.content.matchAll(/"((?:[^"\\]|\\.)*)"|attr\(\s*([\w-]+)\s*\)/g)]
      .map((m) => (m[2] ? el.getAttribute(m[2]) ?? '' : m[1].replace(/\\(.)/g, '$1')))
      .join('').replace(/[-]/g, '').replace(/\s+/g, ' ').trim();
    if (t && elementVisible(el)) emit(t, el);
  };

  // Values that aren't page text: typed input, selected option, button labels, image descriptions.
  const addElementValue = (el) => {
    const tag = el.localName;
    let t = '';
    if (tag === 'input') {
      const type = (el.getAttribute('type') || '').toLowerCase();
      if (TEXT_INPUTS.has(type) && el.value.trim()) t = `[typed: ${el.value.trim()}]`;
      else if (BUTTON_INPUTS.has(type)) t = el.value.trim();
    } else if (tag === 'textarea' && el.value.trim()) t = `[typed: ${el.value.trim()}]`;
    else if (tag === 'select') t = `[selected: ${[...el.selectedOptions].map((o) => o.text.trim()).join(', ')}]`;
    else if (tag === 'img' && el.alt.trim()) t = `[image: ${el.alt.trim()}]`;
    if (t && elementVisible(el)) emit(t.replace(/\s+/g, ' '), el);
  };

  const walk = (node) => {
    for (const n of node.childNodes) {
      if (n.nodeType === Node.TEXT_NODE) { addText(n); continue; }
      if (n.nodeType !== Node.ELEMENT_NODE || SKIP.has(n.localName) || n.hasAttribute('data-tab-chat') || n.getAttribute('role') === 'timer') continue;
      // Skip subtrees that aren't rendered at all (display:none); display:contents has no box but renders children.
      if (!n.getClientRects().length && getComputedStyle(n).display !== 'contents') continue;
      addPseudo(n, '::before');
      addElementValue(n);
      if (n.localName !== 'select' && n.localName !== 'textarea') {
        // Web components, including closed ones (chrome.dom is extension-only and throws for non-HTML elements like <svg>).
        const shadow = (n instanceof HTMLElement && globalThis.chrome?.dom?.openOrClosedShadowRoot?.(n)) || n.shadowRoot;
        if (shadow) walk(shadow);
        walk(n);
      }
      addPseudo(n, '::after');
    }
  };
  walk(document.body);

  return out;
}

// Whole-line filters on the screen text, shared by the extension and the Mac app. They catch text that is
// split across many elements (a timer's digits and units in separate spans):
// - timer lines: nothing left after removing timer words, time units, digits and separators
//   ("Time remaining: 0 h : 12 m : 30 s", "Sisa waktu 01:02", "1h 2m 3s", "Time remaining: h: m: s").
// - the tab (or window) title repeated as a heading on the page.
function cleanText(text, tabTitle = '') {
  const TIMER_PARTS = /\b(?:time|remaining|left|timer|countdown|sisa|waktu|h|hrs?|hours?|m|mins?|minutes?|s|secs?|seconds?|jam|menit|detik)\b|\d+|[\s:.,|\-–⏱⏰⌛⏳]/gi;
  const TIMER_HINT = /:|\b(?:time|timer|countdown|remaining|sisa waktu)\b|\d\s*(?:h|hrs?|hours?|m|mins?|minutes?|s|secs?|seconds?|jam|menit|detik)\b/i; // a bare number ("12") is an answer option, not a timer
  const isTimerLine = (l) => TIMER_HINT.test(l) && !l.replace(/\d+/g, ' ').replace(TIMER_PARTS, ''); // digits first: "1h" has no word boundary
  const norm = (t) => t.toLowerCase().replace(/\s+/g, ' ').trim();
  const title = norm(tabTitle);
  // Short lines only count if they're the whole title, so an option like "Yes" survives a "Yes or No Quiz" title.
  const isTitle = (l) => title && (norm(l) === title || (norm(l).length >= 8 && title.includes(norm(l))));
  return text.split('\n').filter((l) => !isTimerLine(l) && !isTitle(l)).join('\n');
}

// In the floating window the panel is bound to the tab it was opened on (?tab=ID);
// in the side panel it follows whichever tab is active.
const boundTabId = Number(new URLSearchParams(location.search).get('tab')) || null;
const targetTab = async () =>
  boundTabId ? chrome.tabs.get(boundTabId) : (await chrome.tabs.query({ active: true, currentWindow: true }))[0];

// { title, url, text } of what's on screen in the active tab. Throws on pages Chrome won't let us read.
// The Mac app's chrome-shim.js answers the visibleText call with the front window's Accessibility text.
async function grabScreen() {
  const tab = await targetTab();
  const results = await chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, func: visibleText });
  const text = results
    .sort((a, b) => a.frameId - b.frameId) // main frame first
    .map((r) => r.result)
    .filter(Boolean)
    .join('\n\n');
  return { title: tab.title, url: tab.url, text: cleanText(text, tab.title) };
}

// reset=true starts a new conversation; false just refreshes what's on screen.
async function readTab(reset = true) {
  try {
    page = await grabScreen();
    $('page').textContent = page.title || page.url;
    $('page').title = page.url;
    if (reset) { messages = []; showEmpty(); }
    return true;
  } catch (err) {
    showError(`${globalThis.TAB_CHAT_READ_ERROR ?? "I can't read this tab. Chrome doesn't let extensions read chrome:// pages, the Web Store, or the new tab page."} (${err.message})`);
    return false;
  }
}

// Screenshot of the visible part of the target tab as base64 JPEG, scaled to <= 1568px
// (about the largest size Claude reads without downscaling). The floating window hides itself
// for the capture so it doesn't cover the page.
const SHOT_MAX = 1568;
async function screenshot(region = null) {
  const tab = await targetTab();
  if (!tab.active) throw new Error('Switch back to the tab to include a screenshot.');
  const setHidden = (hidden) => chrome.scripting.executeScript({
    target: { tabId: tab.id },
    func: (h) => { const w = document.querySelector('[data-tab-chat]'); if (w) w.style.visibility = h ? 'hidden' : ''; },
    args: [hidden],
  }).catch(() => {}); // e.g. PDF viewer or side panel mode: nothing to hide
  if (boundTabId) { await setHidden(true); await new Promise((r) => setTimeout(r, 80)); } // let the page repaint
  let dataUrl;
  try {
    dataUrl = await chrome.tabs.captureVisibleTab(tab.windowId, { format: 'jpeg', quality: 90 });
  } finally {
    if (boundTabId) await setHidden(false);
  }
  return toJpeg(await (await fetch(dataUrl)).blob(), region);
}

// Any image blob -> base64 JPEG scaled to <= SHOT_MAX. `region` = { rect: {x, y, w, h} in CSS px, vw: viewport width }
// crops first; the capture is in device pixels, so CSS px are scaled by capture width / viewport width.
async function toJpeg(src, region = null) {
  const bmp = await createImageBitmap(src);
  const k = region?.rect ? bmp.width / region.vw : 0;
  const [sx, sy, sw, sh] = k
    ? [region.rect.x * k, region.rect.y * k, region.rect.w * k, region.rect.h * k].map(Math.round)
    : [0, 0, bmp.width, bmp.height];
  const scale = Math.min(1, SHOT_MAX / Math.max(sw, sh));
  const canvas = new OffscreenCanvas(Math.max(1, Math.round(sw * scale)), Math.max(1, Math.round(sh * scale)));
  canvas.getContext('2d').drawImage(bmp, sx, sy, sw, sh, 0, 0, canvas.width, canvas.height);
  const blob = await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.85 });
  const url = await new Promise((resolve) => { const fr = new FileReader(); fr.onload = () => resolve(fr.result); fr.readAsDataURL(blob); });
  return url.split(',')[1];
}

// User turn in each provider's format, with an optional screenshot.
function userContent(openrouter, question, shot) {
  if (!shot) return question;
  const text = `${question}\n\n(A screenshot of the screen, or part of it, is attached.)`;
  return openrouter
    ? [{ type: 'text', text }, { type: 'image_url', image_url: { url: `data:image/jpeg;base64,${shot}` } }]
    : [{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: shot } }, { type: 'text', text }];
}

// Clue only switch: the user wants to work questions out themselves.
const CLUE_RULE =
  '\n\nClue mode is ON, and it overrides any request for the answer. For any question on screen (quiz, exercise, test), explain what it is asking and the idea or concept it tests, then give one or two clues that point toward the answer. Never state the answer, the correct option or its letter, and don\'t rule out options until only one is left.';
// Title, page URL and links in the text cost tokens and rarely help answer, so they aren't sent.
const URLS = /\b(?:https?:\/\/|www\.)\S+/gi;
const stripUrls = (t) => t.replace(URLS, '').replace(/[ \t]{2,}/g, ' ');
const systemPrompt = () => page
  ? `You help the user understand and discuss a web page they have open. Answer from the page content when you can, and say so when the page doesn't cover something.${$('clue').checked ? CLUE_RULE : ''}\n\n<page>\n${stripUrls(page.text)}\n</page>`
  : `You help the user with what's on their screen. Use the attached screenshot when there is one.${$('clue').checked ? CLUE_RULE : ''}`;

// Returns { content, text, refused }; `content` is what goes back into history.
async function callAnthropic(apiKey, model) {
  const res = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-api-key': apiKey,
      'anthropic-version': '2026-10-21',
      'anthropic-beta': 'server-side-fallback-2026-07-01',
      'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({
      model: model || 'claude-opus-5-5',
      max_tokens: 16000,
      output_config: { effort: 'low' },
      fallbacks: 'default',
      system: systemPrompt(),
      messages,
    }),
  });
  const data = await res.json();
  if (!res.ok) throw new Error(data.error?.message ?? `HTTP ${res.status}`);
  const text = data.content.filter((b) => b.type === 'text').map((b) => b.text).join('');
  return { content: data.content, text, refused: data.stop_reason === 'refusal' };
}

// fast=true asks for no thinking. Some models (e.g. Claude Opus/Sonnet 5.5) can't turn it off and
// reject effort "none", so we retry once at the lowest effort they accept.
async function callOpenRouter(apiKey, model, fast, effort = fast ? 'none' : undefined) {
  const res = await fetch('https://openrouter.ai/api/v1/chat/completions', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      authorization: `Bearer ${apiKey}`,
      'x-title': 'Tab Chat',
    },
    body: JSON.stringify({
      model: model || 'anthropic/claude-opus-5.5',
      max_tokens: 8000, // without it OpenRouter reserves the model max and can exceed the key's credit limit
      messages: [{ role: 'system', content: systemPrompt() }, ...messages],
      ...(effort && { reasoning: { effort } }),
    }),
  });
  const data = await res.json();
  if ((!res.ok || data.error) && effort === 'none') return callOpenRouter(apiKey, model, fast, 'low');
  if (!res.ok || data.error) throw new Error(data.error?.message ?? `HTTP ${res.status}`);
  const text = data.choices?.[0]?.message?.content ?? '';
  return { content: text, text, refused: data.choices?.[0]?.finish_reason === 'content_filter' };
}

// label: what to show in the user bubble instead of the raw prompt (auto mode).
const MIN_TEXT = 40; // below this many characters of page text, a screenshot is sent automatically

// read: send the tab's text even when the 📄 Read page switch is off (suggestions and auto-answer need it).
async function ask(question, fast = false, label = question, read = false) {
  if (busy || !question.trim()) return;
  const auto = question === AUTO_PROMPT || question === CLUE_AUTO_PROMPT;
  const attached = auto ? null : attachedShot; // auto-answer leaves your attachment for your own question
  const { apiKey, model } = await chrome.storage.local.get(['apiKey', 'model']);
  if (!apiKey) { openSettings(true); return; }

  setBusy(true);
  const userDiv = addUser(label);
  const pending = addPending();
  // With 📄 Read page on, re-read the screen every question so scrolling and tab switches are picked up.
  // Off: no page text is sent; the question (and any screenshot) is all the model gets.
  page = null;
  if ((read || $('readpage').checked) && !(await readTab(false))) { userDiv.remove(); pending.remove(); setBusy(false); return; }

  // Screenshot when the switch is on, or automatically when the page has almost no readable text
  // (PDFs, image-only or canvas pages).
  const openrouter = apiKey.startsWith('sk-or-');
  let shot = attached;
  if (attached) setAttached(null);
  const wantShot = $('shot').checked || (page && page.text.trim().length < MIN_TEXT);
  if (shot || wantShot) {
    try {
      shot ??= await screenshot();
      const img = document.createElement('img');
      img.className = 'shot';
      img.alt = 'Screenshot sent with this question';
      img.src = `data:image/jpeg;base64,${shot}`;
      userDiv.prepend(img);
    } catch (err) {
      if ($('shot').checked) { fillError(pending, `Couldn't take a screenshot: ${err.message}`); setBusy(false); return; }
    }
  }

  messages.push({ role: 'user', content: userContent(openrouter, question, shot) });
  try {
    const call = openrouter ? callOpenRouter : callAnthropic;
    const { content, text, refused } = await call(apiKey, model, fast); // Anthropic direct always runs at low effort
    messages.push({ role: 'assistant', content });
    if (auto && text.trim() === NO_QUESTION) {
      // Nothing to answer on this screen: undo silently.
      messages.splice(-2);
      userDiv.remove();
      pending.remove();
    } else if (refused) fillError(pending, text || 'The model declined to answer this.');
    else fillAnswer(pending, text || '(empty reply)');
  } catch (err) {
    messages.pop(); // drop the unanswered question so history stays valid
    fillError(pending, err.message, () => { userDiv.remove(); pending.remove(); if (attached) setAttached(attached); ask(question, fast, label, read); });
  }
  setBusy(false);
  scrollDown();
}

function setBusy(on) {
  busy = on;
  $('send').disabled = on || !($('q').value.trim() || attachedShot);
}

// Settings
const providerOf = (key) => (key.startsWith('sk-or-') ? 'OpenRouter' : key.startsWith('sk-ant-') ? 'Anthropic' : null);
const defaultModel = (provider) => (provider === 'Anthropic' ? 'claude-opus-5-5' : 'anthropic/claude-opus-5.5');

async function openSettings(open) {
  $('settingsPanel').hidden = !open;
  $('settings').setAttribute('aria-expanded', String(open));
  if (!open) return;
  const { apiKey = '', model = '' } = await chrome.storage.local.get(['apiKey', 'model']);
  $('key').value = '';
  $('key').placeholder = apiKey ? `Saved ••••${apiKey.slice(-4)} · paste to replace` : 'sk-or-… or sk-ant-…';
  $('model').value = model;
  updateProviderHint(apiKey);
  $(apiKey ? 'model' : 'key').focus();
}

function updateProviderHint(saved = '') {
  const key = $('key').value.trim() || saved;
  const provider = providerOf(key);
  $('provider').className = provider ? 'hint ok' : 'hint';
  $('provider').textContent = provider
    ? `✓ ${provider} key detected. It stays in this browser only.`
    : key ? 'Unrecognized key. Expected sk-or-… (OpenRouter) or sk-ant-… (Anthropic).'
    : 'Paste an OpenRouter or Anthropic key. It stays in this browser only.';
  $('model').placeholder = defaultModel(provider);
}

$('settings').addEventListener('click', () => openSettings($('settingsPanel').hidden));
$('cancel').addEventListener('click', () => openSettings(false));
$('key').addEventListener('input', () => updateProviderHint());
$('togglekey').addEventListener('click', () => {
  const show = $('key').type === 'password';
  $('key').type = show ? 'text' : 'password';
  $('togglekey').textContent = show ? 'Hide' : 'Show';
});
$('save').addEventListener('click', async () => {
  const { apiKey } = await chrome.storage.local.get('apiKey');
  const newKey = $('key').value.trim();
  if (!newKey && !apiKey) { $('key').focus(); return; }
  const update = { model: $('model').value.trim() };
  if (newKey) update.apiKey = newKey;
  await chrome.storage.local.set(update);
  openSettings(false);
  messages = []; // history formats differ per provider; start fresh
  showEmpty();
  $('q').focus();
});

// Screenshot switch: remembered between sessions.
$('shot').addEventListener('change', (e) => chrome.storage.local.set({ shot: e.target.checked }));
chrome.storage.local.get('shot').then(({ shot }) => { $('shot').checked = Boolean(shot); });
// Read page switch (off by default): remembered between sessions.
$('readpage').addEventListener('change', (e) => chrome.storage.local.set({ readpage: e.target.checked }));
chrome.storage.local.get('readpage').then(({ readpage }) => { $('readpage').checked = Boolean(readpage); });

// Clue only switch: remembered between sessions.
$('clue').addEventListener('change', (e) => chrome.storage.local.set({ clue: e.target.checked }));
chrome.storage.local.get('clue').then(({ clue }) => { $('clue').checked = Boolean(clue); });

// Chat
$('newchat').addEventListener('click', () => { messages = []; showEmpty(); $('q').focus(); });
$('ask').addEventListener('submit', (e) => {
  e.preventDefault();
  const q = $('q').value.trim() || (attachedShot ? SHOT_PROMPT : '');
  if (!q || busy) return;
  $('q').value = '';
  autoGrow();
  ask(q);
});
function autoGrow() {
  $('q').style.height = 'auto';
  $('q').style.height = `${$('q').scrollHeight}px`;
  $('send').disabled = busy || !($('q').value.trim() || attachedShot);
}
$('q').addEventListener('input', autoGrow);
$('q').addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); $('ask').requestSubmit(); }
});

// Screenshot from the ⌥⇧S shortcut or a paste: sent immediately (see attachAndSend).
let attachedShot = null; // base64 JPEG
const SHOT_PROMPT = 'Answer the question in this screenshot. If there is no question, say briefly what it shows.';
// Each capture starts a new chat (like the + button), then sends right away with whatever is typed
// in the box as the question (or SHOT_PROMPT). While a reply is still running nothing is cleared or sent:
// the screenshot stays attached for the next send.
const attachAndSend = (b64) => {
  setAttached(b64);
  if (busy) return;
  messages = [];
  showEmpty();
  $('ask').requestSubmit();
};
function setAttached(b64) {
  attachedShot = b64;
  $('attach').hidden = !b64;
  $('attachImg').src = b64 ? `data:image/jpeg;base64,${b64}` : '';
  autoGrow();
}
$('attachRemove').addEventListener('click', () => { setAttached(null); $('q').focus(); });

// The shortcut reaches every open panel; only the one showing that tab takes it.
chrome.runtime.onMessage.addListener((msg) => { if (msg.type === 'capture') captureFor(msg.tabId); });
async function captureFor(tabId) {
  const tab = await targetTab().catch(() => null);
  if (!tab || tab.id !== tabId) return;
  let region = { rect: null }; // whole screen
  try { [{ result: region }] = await chrome.scripting.executeScript({ target: { tabId }, func: selectRegion }); }
  catch {} // page Chrome won't let us script (PDF viewer, Web Store): capture the whole screen
  if (!region) return; // Esc
  try { attachAndSend(await screenshot(region)); }
  catch (err) { showError(`Couldn't take a screenshot: ${err.message}`); }
}

// Runs in the page: dims it, lets you drag a box, resolves { rect, vw } (rect null = click, whole screen) or null (Esc).
// Marked data-tab-chat so visibleText() skips it. Styles via CSSOM, which strict page CSPs allow.
function selectRegion() {
  if (document.querySelector('[data-tab-chat-select]')) return null; // already selecting
  return new Promise((resolve) => {
    const o = document.createElement('div');
    o.setAttribute('data-tab-chat', '');
    o.setAttribute('data-tab-chat-select', '');
    o.tabIndex = -1;
    o.style.cssText = 'position:fixed;inset:0;z-index:2147483647;cursor:crosshair;background:rgba(0,0,0,.25);outline:none';
    const box = document.createElement('div');
    box.style.cssText = 'position:fixed;display:none;pointer-events:none;border:2px solid #f59e0b;background:rgba(255,255,255,.12)';
    const tip = document.createElement('div');
    tip.textContent = 'Drag to capture · Click for the whole screen · Esc to cancel';
    tip.style.cssText = 'position:fixed;top:12px;left:50%;transform:translateX(-50%);padding:6px 12px;border-radius:8px;' +
      'background:#2b2d31;color:#fff;font:13px system-ui,sans-serif;pointer-events:none';
    o.append(box, tip);
    let start = null, rect = null;
    const key = (e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); done(null); } };
    // Remove the overlay and wait two frames so it's gone from the screen before the capture.
    const done = (res) => {
      o.remove();
      removeEventListener('keydown', key, true);
      requestAnimationFrame(() => requestAnimationFrame(() => resolve(res)));
    };
    addEventListener('keydown', key, true);
    o.addEventListener('pointerdown', (e) => { e.preventDefault(); start = [e.clientX, e.clientY]; o.setPointerCapture(e.pointerId); });
    o.addEventListener('pointermove', (e) => {
      if (!start) return;
      rect = { x: Math.min(start[0], e.clientX), y: Math.min(start[1], e.clientY), w: Math.abs(e.clientX - start[0]), h: Math.abs(e.clientY - start[1]) };
      Object.assign(box.style, { display: 'block', left: `${rect.x}px`, top: `${rect.y}px`, width: `${rect.w}px`, height: `${rect.h}px` });
    });
    o.addEventListener('pointerup', () => done({ rect: rect && rect.w >= 8 && rect.h >= 8 ? rect : null, vw: innerWidth }));
    document.documentElement.append(o);
    o.focus();
  });
}

// Pasting an image (e.g. an OS region screenshot copied to the clipboard) attaches it.
$('q').addEventListener('paste', async (e) => {
  const file = [...e.clipboardData.files].find((f) => f.type.startsWith('image/'));
  if (!file) return; // plain text paste
  e.preventDefault();
  try { attachAndSend(await toJpeg(file)); }
  catch (err) { showError(`Couldn't read the pasted image: ${err.message}`); }
});

// Auto-answer: poll the screen; when a new question appears and holds still, answer it.
const AUTO_PROMPT =
  'If the screen shows a question, answer it without explanation. If there is no question on screen, reply with exactly NO_QUESTION and nothing else.';
const CLUE_AUTO_PROMPT =
  'If the screen shows a question, give me a clue for it without the answer. If there is no question on screen, reply with exactly NO_QUESTION and nothing else.';
const NO_QUESTION = 'NO_QUESTION';
const POLL_MS = 2000;
let autoTimer = null;
let answeredLines = null; // significant lines of the last screen we auto-answered
let candidate = null;     // screen seen on the previous poll, waiting to hold still

// Lines of 3+ words, digits masked, so countdown timers and question numbers don't count as changes.
const sigLines = (text) =>
  new Set(text.split('\n').map((l) => l.trim().replace(/\d+/g, '#')).filter((l) => l.split(/\s+/).length >= 3));
const newLineCount = (prev, next) => [...next].filter((l) => !prev.has(l)).length;

async function poll() {
  if (busy) return;
  let shot;
  try { shot = await grabScreen(); } catch { return; } // unreadable tab: just wait
  const lines = sigLines(shot.text);
  // ponytail: "2+ new lines" heuristic; a page that changes one line per question would be missed.
  if (!lines.size || (answeredLines && newLineCount(answeredLines, lines) < 2)) { candidate = null; return; }
  const key = [...lines].join('\n');
  if (candidate !== key) { candidate = key; return; } // wait one more poll so the page finishes loading
  candidate = null;
  answeredLines = lines;
  messages = []; // each auto question starts fresh: no old Q&A resent, fewer input tokens
  const clue = $('clue').checked;
  await ask(clue ? CLUE_AUTO_PROMPT : AUTO_PROMPT, true, clue ? '💡 Auto: clue for new question on screen' : '⚡ Auto: new question on screen', true);
}

function setAuto(on) {
  clearInterval(autoTimer);
  autoTimer = on ? setInterval(poll, POLL_MS) : null;
  answeredLines = null; // turning it on answers what's on screen now
  candidate = null;
  $('autoStatus').textContent = on ? 'Watching for new questions' : '';
  if (on) poll();
}
$('auto').addEventListener('change', (e) => setAuto(e.target.checked));

// Keep the header in sync with the active tab.
async function syncHeader() {
  const tab = await targetTab().catch(() => null);
  $('page').textContent = tab?.title || tab?.url || 'Current tab';
  $('page').title = tab?.url ?? '';
}
chrome.tabs.onActivated.addListener(syncHeader);
chrome.tabs.onUpdated.addListener((id, info, tab) => {
  if ((boundTabId ? id === boundTabId : tab.active) && (info.title || info.url)) syncHeader();
});

(async () => {
  showEmpty();
  syncHeader();
  const { apiKey } = await chrome.storage.local.get('apiKey');
  if (!apiKey) openSettings(true);
  else $('q').focus();
})();
