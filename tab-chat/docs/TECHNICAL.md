# Tab Chat: technical documentation

## Overview

Tab Chat is a Manifest V3 Chrome extension with no build step and no dependencies. All chat logic is in `panel.html` / `panel.js`, which runs in one of two places: a **floating window** on the page (the default), or Chrome's **side panel** (a fallback). The service worker only handles the toolbar icon.

```
tab-chat/
├── manifest.json   Extension manifest (MV3)
├── sw.js           Service worker: toggles the floating window (side panel fallback)
├── panel.html      Side panel markup and the welcome-screen template
├── panel.css       Styles, light/dark theme tokens
├── panel.js        Page reading, API calls, chat UI, settings, auto-answer
├── README.md       User guide
└── docs/
    └── TECHNICAL.md
```

## Manifest and permissions

| Permission | Why |
|---|---|
| `sidePanel` | Fallback chat UI on pages that can't host the floating window |
| `scripting` | Inject the text-reading function and the floating window into the tab |
| `storage` | Save the API key and model choice |
| `host_permissions: <all_urls>` | Read text from any site the user asks about, from inside the side panel. `activeTab` isn't enough, because a click inside the side panel doesn't count as a user gesture on the tab. It also lets the extension call the OpenRouter and Anthropic APIs, and read tab titles for the header. |

`web_accessible_resources` exposes `panel.html`, `panel.css` and `panel.js` so they can load in an iframe on any page. It uses `use_dynamic_url: true`, so sites can't detect the extension by probing a fixed `chrome-extension://<id>/panel.html` URL.

The manifest has no `default_popup`, because `chrome.action.onClicked` only fires without one.

**Leftover side-panel setting:** version 0.1 called `chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true })`. Chrome saves that setting in the profile and keeps it after the code is removed. While it's on, the icon opens the side panel and `onClicked` never fires. `sw.js` therefore sets it back to `false` every time it starts. Verified by restarting Chrome on the same profile: `true` survives without that line, and becomes `false` with it.

## Floating window

`chrome.action.onClicked` in `sw.js`:

1. Pages extensions can't script (anything that isn't `http(s)` or `file`) open the **side panel**. `chrome.sidePanel.open()` is called before any `await`, because it needs the click gesture.
2. Otherwise it injects `toggleOverlay(tabId)` into the page's main frame. If injection fails, it falls back to the side panel.

`toggleOverlay()`, running in the page:

- Removes the window if one exists, so the icon works as a toggle.
- Otherwise creates `<div data-tab-chat>` with a **closed shadow root**, so page CSS can't style it and page scripts can't reach inside. It's appended to `<html>` rather than `<body>`, so apps that replace `<body>` don't remove it.
- Styles it with a **constructed stylesheet** (`adoptedStyleSheets`), not a `<style>` tag. A strict page Content-Security-Policy (`style-src`) blocks inline `<style>` tags but not constructed sheets.
- Contains a title bar (drag, **–** minimize, **×** close) and an `<iframe src="panel.html?tab=<id>">`. The iframe is an extension page, so it has the full `chrome.*` APIs. A page `frame-src` CSP doesn't block it.
- The iframe is **`credentialless`**. Sites that turn on cross-origin isolation, such as WhatsApp Web (`Cross-Origin-Embedder-Policy: require-corp`), block any frame that doesn't opt in, and Chrome shows "<id> refused to connect". Extension pages can't send the required headers. Adding the manifest key `cross_origin_embedder_policy: require-corp` was tested and still failed. A credentialless iframe is exempt from the check. Inside it the panel works unchanged: `chrome.*` APIs, `chrome.storage`, page reading, screenshots and API calls. Only cookies and web storage are temporary, and the panel uses neither.
- **Dragging** uses pointer capture on the title bar, and turns off pointer events on the iframe while dragging so the iframe can't swallow moves. **Resizing** uses native CSS `resize: both`.

**Tab binding:** `panel.js` reads `?tab=` into `boundTabId`. When it's set, `targetTab()` returns that tab instead of the active one. So the floating window keeps reading its own tab, and polling for auto-answer doesn't jump to another tab. In the side panel there is no `?tab=`, so it follows the active tab.

**Not reading itself:** `visibleText()` skips `[data-tab-chat]` while walking, and treats it as see-through in the layer check. Page text under the floating window is still read.

**Limits:**
- The window disappears on a full page load or navigation; it isn't re-injected.
- The page can detect the `[data-tab-chat]` element (but not what's inside it).
- Clicking into the window moves focus out of the page, which fires the page's `blur` event.
- The conversation lives in the iframe and is lost when the window closes.

## Request flow

```
User asks a question
  │
  ├─ readTab(false)
  │    ├─ executeScript(visibleText, allFrames: true) → visible text of each frame
  │    ├─ cleanText(text, tab.title)                  → drop timer and title lines
  │    page = { title: tab.title, url: tab.url, text }
  │
  ├─ messages.push({ role: 'user', content: question })
  │
  ├─ key starts with "sk-or-" ? callOpenRouter : callAnthropic
  │    system prompt = instructions + <page>visible text, URLs removed</page>
  │
  └─ success → push assistant reply into messages, render it
     failure → pop the question from messages, show error + "Try again"
```

The page text goes in the **system prompt**, not in the messages. Each question re-reads the screen and rebuilds the system prompt, so the model always sees the current screen while the conversation history stays intact.

## Reading visible text: `visibleText()`

This function is injected into every frame of the tab with `chrome.scripting.executeScript({ allFrames: true })`. It has to be self-contained, because Chrome serializes it and runs it in the page. The goal is to return **what a person can see**, not what's in the DOM.

### Walk

It walks `document.body` recursively:
- Skips `script`, `style`, `noscript`, `template`, and subtrees with no layout box (`display: none`). `display: contents` is kept.
- Descends into **shadow roots** (web components), nested ones included. Closed shadow roots are reached with `chrome.dom.openOrClosedShadowRoot()`, which is available to extension scripts only. That call **throws for non-HTML elements such as `<svg>`**, so it's only called for `HTMLElement`s. Before this guard, one inline SVG icon made the whole frame read as empty.
- Content slotted into a component is read from the page's normal DOM.

### What counts as visible

A piece of text is kept only if all of these are true:

1. **Rendered and not hidden:** `el.checkVisibility({ opacityProperty, visibilityProperty })` is true. This covers `display: none`, `visibility: hidden` and `opacity: 0` on any ancestor.
2. **Visible glyphs:** the text fill color isn't fully transparent, unless an ancestor uses `background-clip: text` (gradient headings).
3. **In the viewport:** one of its boxes (`Range.getClientRects()`) has non-zero size and overlaps the viewport.
4. **Not covered:** `elementsFromPoint()` at the center of that box, called on the node's own root (`el.getRootNode()`) so it works inside shadow roots, lists every layer top-down. Walking that list:
   - If the layer is the text's element, inside it, or containing it, the text is visible.
   - If the layer is **see-through**, it's skipped. See-through means `opacity < 0.1`, or a background with alpha < 0.1, no background image, no `backdrop-filter`, and not an image, video, canvas, frame or form control.
   - Otherwise the text is covered and dropped.

   This makes transparent anti-copy overlays harmless, while real modals and opaque cards still hide what's under them.

### What else is read

| Source | Output |
|---|---|
| `::before` / `::after` text (quoted strings and `attr()`) | Inline text. Icon-font glyphs (Unicode private-use characters) are removed. |
| Text inputs and textareas with a value | `[typed: …]` |
| `<select>` | `[selected: …]` |
| Submit, button and reset inputs | Their label |
| `<img alt>` | `[image: …]` |

Password, hidden, checkbox, radio and file inputs are ignored. Each of these must also be visible, using the same checks on the element.

### Output

Text is joined with a new line when the nearest block-level ancestor changes, otherwise with a space, so inline links and bold text stay in their sentence. Frames smaller than 100×100 px are skipped (tracking pixels, widgets). Results are sorted by `frameId`, which puts the main frame first, and joined with blank lines.

**Why frames matter:** Some sites embed their main content, such as an online quiz, in an `<iframe>` on top of another page. `document.body.innerText` on the top frame returns the page underneath and never the frame content.

**Performance:** computed-style lookups are cached per element. A page with about 20,000 elements (4,000 paragraphs plus a hidden 3,000-link menu) took about 110 ms.

### Known limits

- Only one point per text box is checked. A box that is half covered counts as fully visible or fully hidden, depending on its center.
- Inside an iframe, the check only knows that iframe's own viewport. It can't tell when the iframe itself is covered by something in the parent page.
- A layer with `pointer-events: none` doesn't show up in `elementsFromPoint()`, so an opaque overlay with `pointer-events: none` doesn't hide what's under it.
- Not readable as text, because there is no text in the page: images (except `alt`), photos of documents, `<canvas>` apps (Google Docs and Sheets, Figma, Flutter web, games), video and native `<track>` captions, and PDFs in Chrome's viewer. These are covered by **screenshots** instead.
- Fonts that scramble their characters (an anti-copy trick) produce gibberish.
- Pages Chrome won't let extensions read: `chrome://`, the Chrome Web Store, other extensions, `file://` (unless enabled), Incognito (unless enabled), sites excluded by the extension's "Site access" setting, and sites blocked by an enterprise policy.

## Providers

The provider is chosen by key prefix: `sk-or-` goes to OpenRouter, anything else to Anthropic.

### Anthropic (`callAnthropic`)

- `POST https://api.anthropic.com/v1/messages`
- Headers: `x-api-key`, `anthropic-version: 2026-10-21`, `anthropic-beta: server-side-fallback-2026-07-01`, and `anthropic-dangerous-direct-browser-access: true` (needed for calls straight from a browser)
- Body: `model` (default `claude-opus-5-5`), `max_tokens: 16000`, `output_config.effort: "low"`, `fallbacks: "default"`, `system`, `messages`
- `fallbacks: "default"` retries a safety refusal on another model inside the same request. `stop_reason: "refusal"` is shown as an error bubble.
- Assistant replies are stored as the **full `content` array**, thinking blocks included, and sent back unchanged. Claude Opus 5.5 rejects a history whose thinking blocks were removed or edited.
- It uses `fetch` instead of the official SDK, because the SDK would need a bundler.

### OpenRouter (`callOpenRouter`)

- `POST https://openrouter.ai/api/v1/chat/completions` with `Authorization: Bearer <key>` and `X-Title: Tab Chat`
- Body: `model` (default `anthropic/claude-opus-5.5`), `max_tokens: 8000`, messages in OpenAI format with the system prompt as the first message
- **`max_tokens` is required in practice.** Without it, OpenRouter reserves the model's maximum output (65,536 tokens) against the key's credit limit and can reject the request with "This request requires more credits".
- Assistant replies are stored as plain strings.
- `finish_reason: "content_filter"` is shown as an error bubble.

### ⚡ Quick answer

The ⚡ chip has a `data-fast` attribute, which makes the panel call `ask(question, true)`.

- **OpenRouter:** sends `reasoning: { effort: "none" }`. Models with mandatory reasoning (for example `anthropic/claude-opus-5.5` and `claude-sonnet-5.5`) reject `"none"`, so any failure with `"none"` is retried once with `reasoning: { effort: "low" }`. `GET /api/v1/models` shows each model's `reasoning.mandatory` and `supported_efforts`.
- **Anthropic:** no change. Every request already runs at `effort: "low"`, and thinking can't be disabled on Claude Opus 5.5.
- Normal OpenRouter questions send no `reasoning` field, so they use the model's default (`high` for Opus 5.5).

### Auto-answer

The **Auto-answer** switch (`#auto`) starts `setInterval(poll, 2000)` in the panel page. The side panel is a normal page that stays alive while it's open, so a timer there is fine. A service-worker timer would not be.

`poll()`:

1. Skips if a request is running (`busy`), and stays silent on tabs that can't be read.
2. Calls `grabScreen()` and reduces the text to its **significant lines**: lines of 3 or more words, with digits replaced by `#`. Masking digits makes question numbers count as unchanged. Countdown timers never get this far: `visibleText()` drops `role="timer"` elements and text nodes that are a clock (`00:45`, `1:02:33`) with at most 3 other words ("Sisa waktu 00:45"), so they aren't sent to the model either. Then `grabScreen()` runs `cleanText()` on the whole text, which filters whole lines. It's a separate function, shared with the macOS app, and which catches timers split across elements ("Time remaining: 0 h : 12 m : 30 s", "1h 2m 3s"): a line with a colon, a time unit after a digit, or a timer word, that is empty once timer words, units, digits and separators are removed, is dropped. A bare number ("12") stays, since it may be an answer option. Lines that repeat the tab title (from the tab object; the whole title, or a part of it at least 8 characters long) are dropped as well.
3. Treats the screen as **new** if it has at least 2 significant lines that weren't on the last answered screen. Question 3 that shares a reading passage with question 2 still counts as new, because its question and options lines change.
4. **Waits for one more poll** with the same significant lines before answering, so a page that is still loading or animating isn't answered half-drawn.
5. Calls `ask(AUTO_PROMPT, fast = true, label)`. The prompt asks for an answer without explanation, or exactly `NO_QUESTION` when there's nothing to answer. A `NO_QUESTION` reply is removed from the UI and from `messages`.

Turning the switch on resets `answeredLines`, so the question currently on screen is answered right away.

**Known limits:** a page whose next question changes only one line of 3 or more words won't be detected. Very dynamic pages (live feeds, chat) will trigger repeatedly; each trigger is a billed request. Each auto-answer clears `messages` first, so earlier questions aren't resent (lower cost). Earlier answers stay visible in the panel, and a typed follow-up ("why?") still sees the latest auto-answered question.

### 📄 Read page

`#readpage` (saved as `readpage`, default off). `ask()` sets `page = null` and only calls `readTab()` when the switch is on or the caller passes `read = true` (welcome chips and auto-answer; **Try again** keeps the flag). With `page` null, `systemPrompt()` has no `<page>` block, and the automatic screenshot for text-poor pages (`MIN_TEXT`) doesn't apply. Opening the panel never reads the tab; `syncHeader()` only uses the tab's title from `chrome.tabs`.

### 💡 Clue only

The **💡 Clue only** switch (`#clue`, saved as `clue` in `chrome.storage.local`) appends `CLUE_RULE` to the system prompt. `systemPrompt()` runs on every request, so it applies to typed questions, chips and auto-answer, and flipping it mid-chat takes effect on the next question. The rule says it overrides requests for the answer, so the ⚡ chip also gets a clue while the switch is on. Auto-answer sends `CLUE_AUTO_PROMPT` instead of `AUTO_PROMPT`; both use the same `NO_QUESTION` reply. Nothing technically stops the model from giving the answer away: the prompt is the only guard.

### Attached screenshots (shortcut and paste)

- `manifest.json` declares a `capture` command (default Alt+Shift+S). `sw.js` forwards it as `{ type: 'capture', tabId }` with `chrome.runtime.sendMessage`. Every open panel (floating windows and the side panel) receives it, and only the one whose `targetTab()` matches `tabId` acts. It injects `selectRegion()` into the page: a dimmed full-screen overlay where you drag a box. It resolves `{ rect, vw }` (CSS px and viewport width; `rect` null on a plain click = whole screen) or `null` on Esc, after removing itself and waiting two frames so it isn't in the capture. `screenshot(region)` then captures the tab and `toJpeg()` crops by `capture width / vw` (device pixel ratio) before scaling. Pages that can't be scripted (PDF viewer) skip selection and send the whole screen. If no panel is open the message has no receiver and is dropped.
- A `paste` on `#q` with an image file runs it through `toJpeg()` (the same scaling `screenshot()` uses, so pasted images are JPEG, at most 1,568px).
- Both call `attachAndSend()`: set `attachedShot` (shown in `#attach`), clear `messages` and the log like the **+** button, and `requestSubmit()` the form at once. The question is the box's text, or `SHOT_PROMPT` when it's empty. If `busy`, nothing is cleared or sent and the attachment waits for a manual send. `ask()` uses `attachedShot` as `shot` instead of capturing, then clears it. Auto-answer never uses it. **Try again** restores it.
- The OS screenshot keys can't be intercepted by an extension, so region captures come in through paste.

### 📷 Screenshots

`ask()` attaches a screenshot when the **📷 Screenshot** switch (`#shot`, saved as `shot` in `chrome.storage.local`) is on, or when the page text is shorter than `MIN_TEXT` (40 characters). The second case covers PDFs, canvas apps and image-only pages without the user doing anything.

`screenshot()`:

1. Requires the target tab to be the active tab in its window, because `captureVisibleTab` only captures what's showing.
2. In the floating window, hides `[data-tab-chat]` (`style.visibility`, via `executeScript`), waits 80 ms for a repaint, captures, and restores it in a `finally`. Setting styles from script is allowed under strict page CSPs.
3. `chrome.tabs.captureVisibleTab(windowId, { format: 'jpeg' })`. This needs the `<all_urls>` host permission, which Tab Chat already has. It works on the PDF viewer too.
4. Scales the image down to at most **1,568 px** on the long side with an `OffscreenCanvas`, roughly the largest size Claude reads without downscaling it itself, and re-encodes it as JPEG at quality 0.85. A 1000×700 test capture was about 16 KB.

`userContent()` builds the user turn per provider:
- **Anthropic:** `[{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data } }, { type: 'text', text }]`
- **OpenRouter:** `[{ type: 'text', text }, { type: 'image_url', image_url: { url: 'data:image/jpeg;base64,…' } }]`

The text gets a note that a screenshot of the visible screen is attached. The page text still goes in the system prompt, so the model gets both.

**Cost:** Claude counts an image as about `width × height / 750` tokens, so 1,568 × 980 is about 2,000 tokens. Screenshots stay in `messages` and are resent with every later question in the conversation. They aren't stripped, because for Anthropic, editing earlier turns can conflict with the rule that thinking blocks are passed back unchanged. Auto-answer clears history for every question anyway.

**If capture fails:** with the switch on, the error is shown. With only the automatic fallback, the question is sent as text.

### Switching providers

OpenRouter and Anthropic store history in different formats, so saving settings clears the conversation.

## State

| Data | Where | Lifetime |
|---|---|---|
| `apiKey`, `model` | `chrome.storage.local` | Until the extension is removed |
| `page` (title, URL, visible text) | Variable in `panel.js` | Until the panel is closed |
| `messages` (conversation) | Variable in `panel.js` | Until the panel is closed, **+** is clicked, or settings are saved |

The service worker holds no state.

## UI

- **Header:** shows the active tab's title, kept current through `chrome.tabs.onActivated` and `onUpdated`.
- **Welcome screen:** cloned from `<template id="empty">`. Its chips call `ask()` with the chip text, minus the ⚡ prefix.
- **Rendering:** user messages and errors use `textContent`. Assistant replies go through `renderMarkdown()`, which **escapes all HTML first** and then turns a small Markdown subset into tags: fenced code, inline code, bold, italic, headings, and ordered and unordered lists. Model and page text therefore can't inject markup. Links and tables aren't converted.
- **Theme:** CSS custom properties on `:root`, overridden in `@media (prefers-color-scheme: dark)`.
- **Accessibility:** buttons have labels, the message log is `aria-live="polite"`, focus outlines are visible, and the typing dots stop animating under `prefers-reduced-motion`.

## Security notes

- The API key is stored unencrypted in extension storage and sent straight from the browser. That's fine for personal use. For a published extension, route requests through your own backend so users don't need provider keys.
- Page text is untrusted. It's sent to the model inside a `<page>` block, without the tab's title and URL and with URLs in the text removed (to save tokens), and anything shown in the UI is escaped. A page could still contain text that tries to steer the model (prompt injection). The model has no tools, so the worst outcome is a misleading answer.
- `<all_urls>` is broad. Chrome Web Store review will ask for a justification.

## Testing

There is no test suite. Changes so far were checked in headless Chrome with Playwright, with `chrome.*` and `fetch` stubbed:

- `visibleText()` in the **real extension** (Chrome for Testing with Tab Chat loaded, `run.mjs` harness): every frame type (srcdoc, about:blank, cross-origin, sandboxed, data:, blob:), transparent and near-transparent overlays, `opacity: 0` overlays, gradient text, CSS-generated text and `attr()`, typed values, selected option, alt text and closed shadow roots are read. Opaque covers, `opacity: 0` and transparent-color text, `visibility: hidden`, `display: none`, password values, canvas and icon glyphs are not. The PDF viewer returns nothing, and `chrome://` is refused.
- `visibleText()` with web components: open, closed and nested shadow roots and slotted text are read; shadow text under an overlay is dropped.
- `visibleText()` on a sample page: keeps visible text, inline links and overlays; drops hidden, below-the-fold and covered text, scripts and styles.
- UI screenshots in light and dark mode: welcome screen, a formatted answer, settings.
- Screenshots in the real extension (`shot.mjs`, fake API): the switch on gives an image part in both the Anthropic and the OpenRouter format, plus a preview in the message. A text-heavy page with the switch off sends text only. A canvas-only page and a PDF trigger the automatic screenshot. The saved captures show the page without the floating window, and show the PDF viewer's contents.
- Floating window on a page with WhatsApp Web's headers (`coep.mjs`, `shot-coep.mjs`): without `credentialless` the frame is blocked (same broken-page icon as on WhatsApp). With it, the panel loads, the chrome APIs and storage work, the page is read, and questions with screenshots are sent in both API formats.
- Floating window in the real extension (`overlay.mjs`): it opens, the iframe gets `chrome.*` APIs and the right `boundTabId`, it reads page text including text under the window but not its own, dragging moves it, and the icon toggles it closed. On a page with a strict CSP (`default-src 'self'; frame-src 'none'`) it is still styled and working.
- Auto-answer: a simulated quiz with a ticking timer. Question 2 was answered once despite the timer, question 3 (same passage) was detected and answered, and a "thank you" screen's `NO_QUESTION` reply was hidden.
- ⚡ flow: the first request sends `effort: "none"`, the retry after a 400 sends `effort: "low"`, and normal questions send no `reasoning`.

To test by hand: load the folder unpacked, open DevTools on the side panel (right-click inside it, then **Inspect**), and check the Network tab while asking questions.

## Ideas for later

- Stream replies word by word (SSE), so the wait feels shorter.
- Fuller Markdown with a sanitizer, for tables and links.
- Keep the conversation when the panel is closed (`chrome.storage.session`).
- A per-question thinking-level setting for normal questions.
- Icons (16, 48 and 128 px) and a `CHROMEWEBSTORE.md` before publishing.
