import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { renderInlineReadAuthBanner } from "../src/components/chrome.ts";
import { morphElement } from "../src/components/domMorph.ts";
import { sanitizeInputValue } from "../src/components/inputSanitize.ts";
import {
  formatModelFirmwareText,
  sanitizeStrictHex,
} from "../src/components/settingsFormat.ts";
import { computeSmsCounterLocal } from "../src/components/smsCounter.ts";
import { SmsDraftSyncController } from "../src/components/smsDraftSync.ts";
import { DeferredStateQueue } from "../src/components/stateQueue.ts";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, "..");

test("SVG icon click delegation resolves enclosing [data-action] button (Element vs HTMLElement)", () => {
  // Simulate WebView2/DOM inheritance hierarchy:
  // EventTarget -> Node -> Element -> { HTMLElement, SVGElement }
  class MockElement {
    constructor(tag, attrs = {}, parent = null) {
      this.tag = tag;
      this.attrs = attrs;
      this.parent = parent;
    }
    closest(selector) {
      if (selector === "[data-action]") {
        let cur = this;
        while (cur) {
          if (cur.attrs["data-action"]) return cur;
          cur = cur.parent;
        }
      }
      return null;
    }
  }
  class MockHTMLElement extends MockElement {}
  class MockSVGElement extends MockElement {}

  const gearButton = new MockHTMLElement("button", {
    "data-action": "open-settings",
  });
  const gearSvg = new MockSVGElement("svg", {}, gearButton);
  const gearPath = new MockSVGElement("path", {}, gearSvg);

  // Unfixed predicate (`instanceof HTMLElement`) drops clicks on `<svg>` / `<path>`!
  const unfixedResolve = (evTarget) =>
    evTarget instanceof MockHTMLElement
      ? evTarget.closest("[data-action]")
      : null;
  assert.equal(unfixedResolve(gearPath), null);

  // Fixed predicate (`instanceof Element`) resolves `<button data-action="open-settings">` on 1st click!
  const fixedResolve = (evTarget) =>
    evTarget instanceof MockElement ? evTarget.closest("[data-action]") : null;
  assert.equal(fixedResolve(gearPath), gearButton);

  // Verify production source files (or isolated red-green test fixtures via env override)
  // never guard `.closest(...)` with `instanceof HTMLElement` (which rejects `SVGElement`),
  // and enforce `button[data-action] * { pointer-events: none; }` + pointerdown deferral guard.
  const mainTsPath =
    process.env.MIFIBAR_TEST_MAIN_TS ?? path.join(rootDir, "src/main.ts");
  const inputsTsPath =
    process.env.MIFIBAR_TEST_INPUTS_TS ??
    path.join(rootDir, "src/components/inputs.ts");
  const themeCssPath =
    process.env.MIFIBAR_TEST_THEME_CSS ??
    path.join(rootDir, "src/styles/theme.css");

  const mainTs = fs.readFileSync(mainTsPath, "utf8");
  const inputsTs = fs.readFileSync(inputsTsPath, "utf8");
  const themeCss = fs.readFileSync(themeCssPath, "utf8");

  const brokenClosestGuard =
    /instanceof\s+HTMLElement\s*\?\s*[^:;]+\.closest(?:<[^>]+>)?\(/;
  // Paired positive check proving `brokenClosestGuard` catches the exact unfixed TS pattern:
  assert.match(
    'const target =\n  ev.target instanceof HTMLElement\n    ? ev.target.closest<HTMLElement>("[data-action]")\n    : null;',
    brokenClosestGuard,
  );

  assert.doesNotMatch(mainTs, brokenClosestGuard);
  assert.doesNotMatch(inputsTs, brokenClosestGuard);
  assert.match(
    mainTs,
    /ev\.target\s+instanceof\s+Element\s*\?\s*ev\.target\.closest/,
  );
  assert.match(mainTs, /isPointerDownOnAction/);
  assert.match(
    themeCss,
    /button\[data-action\]\s*\*\s*\{\s*pointer-events:\s*none;\s*\}/,
  );
});

test("Zero-gutter overlay scrollbar, flush SMS pre-wrap body, and Mac SMS action parity", () => {
  const themeCss = fs.readFileSync(
    path.join(rootDir, "src/styles/theme.css"),
    "utf8",
  );
  const smsTs = fs.readFileSync(
    path.join(rootDir, "src/views/SmsView.ts"),
    "utf8",
  );
  const mainTs = fs.readFileSync(path.join(rootDir, "src/main.ts"), "utf8");
  const scrollbarTs = fs.readFileSync(
    path.join(rootDir, "src/components/scrollbar.ts"),
    "utf8",
  );

  // 1. `.magpie-scroll` must hide native layout-reserving scrollbars (`scrollbar-width: none`)
  //    and render `.magpie-scrollbar-rail` overlay so left/right 16px margins stay strictly symmetric.
  assert.match(themeCss, /\.magpie-scroll\s*\{[^}]*scrollbar-width:\s*none;/);
  assert.doesNotMatch(themeCss, /overflow-y:\s*overlay/);
  assert.match(scrollbarTs, /magpie-scrollbar-rail/);

  // 2. `.mono` must include Microsoft YaHei UI fallback before sans-serif (never bare `monospace` -> SimSun).
  assert.match(themeCss, /\.mono\s*\{[^}]*Microsoft YaHei UI/);
  assert.doesNotMatch(themeCss, /\.mono\s*\{[^}]*ui-monospace,\s*monospace/);

  // 3. `.sms-body-text` (`white-space: pre-wrap`) must never wrap `${escapeHtml(...)}` with template newlines/spaces.
  const indentedPreWrap = /class="sms-body-text">\s+\$\{/;
  assert.match(
    '<div class="sms-body-text">\n        ${escapeHtml(cleanBody)}\n      </div>',
    indentedPreWrap,
  );
  assert.doesNotMatch(smsTs, indentedPreWrap);
  assert.match(
    smsTs,
    /<div class="sms-body-text">\$\{escapeHtml\(cleanBody\)\}<\/div>/,
  );

  // 4. Extra `"复制"` (`copy-sms-body`) button must remain absent (matching macOS `SmsTabView.swift`).
  assert.doesNotMatch(smsTs, /copy-sms-body/);
  assert.doesNotMatch(mainTs, /copy-sms-body/);

  // 5. Persistent `.magpie-scroll` spine patcher + wheel-settle guard + cross-manifest semver parity.
  assert.match(mainTs, /patchAppDomPreservingScroll/);
  assert.match(mainTs, /isWheelScrolling\(\)/);
  assert.doesNotMatch(
    themeCss,
    /\.magpie-scrollbar-rail\s*\{[^}]*transition:\s*opacity/,
  );
  const pkgJson = JSON.parse(
    fs.readFileSync(path.join(rootDir, "package.json"), "utf8"),
  );
  const tauriConf = JSON.parse(
    fs.readFileSync(path.join(rootDir, "src-tauri/tauri.conf.json"), "utf8"),
  );
  const tauriCargoToml = fs.readFileSync(
    path.join(rootDir, "src-tauri/Cargo.toml"),
    "utf8",
  );
  const coreCargoToml = fs.readFileSync(
    path.join(rootDir, "crates/mifibar-core/Cargo.toml"),
    "utf8",
  );
  const tauriCargoVer = tauriCargoToml.match(
    /^\[package\][\s\S]*?^version\s*=\s*"([^"]+)"/m,
  )?.[1];
  const coreCargoVer = coreCargoToml.match(
    /^\[package\][\s\S]*?^version\s*=\s*"([^"]+)"/m,
  )?.[1];
  assert.match(pkgJson.version, /^\d+\.\d+\.\d+$/);
  assert.equal(pkgJson.version, tauriConf.version);
  assert.equal(tauriCargoVer, pkgJson.version);
  assert.equal(coreCargoVer, pkgJson.version);
  // 6. `scrollbar.ts` must never attach `{ passive: false }` wheel listeners or synthetic JS overscroll timers.
  const nonPassiveWheel = /passive:\s*false/;
  assert.match("{ passive: false }", nonPassiveWheel);
  assert.doesNotMatch(scrollbarTs, nonPassiveWheel);
  assert.doesNotMatch(scrollbarTs, /applyElasticOverscroll/);
  assert.match(scrollbarTs, /passive:\s*true/);
});

// Helper minimal DOM implementation for executing `morphElement` directly under Node.
class MockDomNode {
  constructor(nodeType, nodeValue = null) {
    this.nodeType = nodeType;
    this.nodeValue = nodeValue;
    this.parentNode = null;
    this.childNodes = [];
    this.movedCount = 0;
  }
  get firstChild() {
    return this.childNodes[0] ?? null;
  }
  get nextSibling() {
    if (!this.parentNode) return null;
    const idx = this.parentNode.childNodes.indexOf(this);
    return idx >= 0 ? (this.parentNode.childNodes[idx + 1] ?? null) : null;
  }
  remove() {
    if (!this.parentNode) return;
    const idx = this.parentNode.childNodes.indexOf(this);
    if (idx >= 0) this.parentNode.childNodes.splice(idx, 1);
    this.parentNode = null;
  }
  insertBefore(node, ref) {
    if (node.parentNode === this) {
      node.movedCount += 1;
    }
    if (node.parentNode) {
      node.remove();
    }
    node.parentNode = this;
    if (ref) {
      const idx = this.childNodes.indexOf(ref);
      if (idx >= 0) {
        this.childNodes.splice(idx, 0, node);
        return node;
      }
    }
    this.childNodes.push(node);
    return node;
  }
}

class MockDomElement extends MockDomNode {
  constructor(tagName, attrs = {}, children = [], ns = "http://www.w3.org/1999/xhtml") {
    super(1, null);
    this.tagName = tagName.toUpperCase();
    this.namespaceURI = ns;
    this._attrs = new Map(Object.entries(attrs));
    this.value = attrs.value ?? "";
    for (const child of children) {
      this.insertBefore(child, null);
    }
  }
  get id() {
    return this._attrs.get("id") ?? "";
  }
  get attributes() {
    return Array.from(this._attrs.entries()).map(([name, value]) => ({ name, value }));
  }
  getAttribute(name) {
    return this._attrs.has(name) ? this._attrs.get(name) : null;
  }
  setAttribute(name, value) {
    this._attrs.set(name, String(value));
  }
  removeAttribute(name) {
    this._attrs.delete(name);
  }
}

function textNode(str) {
  return new MockDomNode(3, str);
}

test("In-place DOM morph preserves input/textarea instances, focused value, password secrecy, and stationary scroll spine", () => {
  const liveInput = new MockDomElement("input", {
    id: "sms-recipient-input",
    type: "text",
    value: "",
  });
  liveInput.value = "10086"; // User typed live value (HTML attr still "")

  const liveTextarea = new MockDomElement("textarea", {
    id: "sms-body-textarea",
  });
  liveTextarea.value = "正在输入多行短信\n第二行";

  const livePwd = new MockDomElement("input", {
    id: "router-cred-input",
    type: "password",
    "data-no-attr-value": "true",
  });
  livePwd.value = "my-secret-pass";

  const liveRail = new MockDomElement("div", {
    class: "magpie-scrollbar-rail visible",
    "data-morph-skip": "true",
  });
  const liveScroller = new MockDomElement("div", {
    class: "magpie-scroll",
    "data-scroll-key": "sms",
    "data-morph-preserve-style": "true",
    style: "overflow-y: auto;",
  }, [
    new MockDomElement("div", { class: "scroll-stack" }, [
      new MockDomElement("article", { "data-key": "sms:1:t1" }, [textNode("old body")]),
    ]),
  ]);
  const liveScrollWrap = new MockDomElement(
    "div",
    { class: "magpie-scroll-wrap", "data-key": "scroll:sms" },
    [liveScroller, liveRail],
  );
  const liveCompose = new MockDomElement(
    "div",
    { "data-key": "sms-compose" },
    [liveInput, liveTextarea, livePwd],
  );
  const liveRoot = new MockDomElement("div", { "data-key": "view:sms" }, [
    liveCompose,
    liveScrollWrap,
  ]);

  // Morph #1: backend poll arrives while `liveInput` is focused & password is unfocused.
  const nextInput = new MockDomElement("input", {
    id: "sms-recipient-input",
    type: "text",
    value: "1008", // stale backend value
  });
  const nextTextarea = new MockDomElement("textarea", {
    id: "sms-body-textarea",
  });
  nextTextarea.value = "同步后的短信";
  const nextPwd = new MockDomElement("input", {
    id: "router-cred-input",
    type: "text", // toggled visibility in-place
    "data-no-attr-value": "true",
  });
  const nextRoot1 = new MockDomElement("div", { "data-key": "view:sms" }, [
    new MockDomElement("div", { "data-key": "sms-compose" }, [
      nextInput,
      nextTextarea,
      nextPwd,
    ]),
    new MockDomElement(
      "div",
      { class: "magpie-scroll-wrap", "data-key": "scroll:sms" },
      [
        new MockDomElement("div", {
          class: "magpie-scroll",
          "data-scroll-key": "sms",
          "data-morph-preserve-style": "true",
        }, [
          new MockDomElement("div", { class: "scroll-stack" }, [
            new MockDomElement("article", { "data-key": "sms:1:t1" }, [textNode("updated body")]),
          ]),
        ]),
        new MockDomElement("div", {
          class: "magpie-scrollbar-rail",
          "data-morph-skip": "true",
        }),
      ],
    ),
  ]);

  const cardBefore = liveScroller.childNodes[0].childNodes[0];
  morphElement(liveRoot, nextRoot1, { activeElement: liveInput });

  // Exact DOM instances preserved (zero teardown!).
  assert.equal(liveRoot.childNodes[0].childNodes[0], liveInput);
  assert.equal(liveRoot.childNodes[0].childNodes[1], liveTextarea);
  assert.equal(liveRoot.childNodes[0].childNodes[2], livePwd);
  assert.equal(liveRoot.childNodes[1], liveScrollWrap);
  assert.equal(liveScroller.childNodes[0].childNodes[0], cardBefore);
  assert.equal(cardBefore.childNodes[0].nodeValue, "updated body");

  // Focused input keeps user's live `.value`; unfocused textarea syncs; password never cleared & flips `type` in place.
  assert.equal(liveInput.value, "10086");
  assert.equal(liveTextarea.value, "同步后的短信");
  assert.equal(livePwd.value, "my-secret-pass");
  assert.equal(livePwd.getAttribute("type"), "text");
  assert.equal(livePwd.getAttribute("value"), null);

  // Scrollbar rail (`data-morph-skip`) keeps `.visible`, scroller keeps runtime `style`.
  assert.equal(liveRail.getAttribute("class"), "magpie-scrollbar-rail visible");
  assert.equal(liveScroller.getAttribute("style"), "overflow-y: auto;");

  // Morph #2: closing `sms-compose` above `scroll:sms` must NEVER move `liveScrollWrap` in the DOM!
  const nextRoot2 = new MockDomElement("div", { "data-key": "view:sms" }, [
    new MockDomElement(
      "div",
      { class: "magpie-scroll-wrap", "data-key": "scroll:sms" },
      [
        new MockDomElement("div", {
          class: "magpie-scroll",
          "data-scroll-key": "sms",
          "data-morph-preserve-style": "true",
        }, [
          new MockDomElement("div", { class: "scroll-stack" }, [
            new MockDomElement("article", { "data-key": "sms:1:t1" }, [textNode("updated body")]),
          ]),
        ]),
        new MockDomElement("div", {
          class: "magpie-scrollbar-rail",
          "data-morph-skip": "true",
        }),
      ],
    ),
  ]);
  morphElement(liveRoot, nextRoot2, { activeElement: null });
  assert.equal(liveRoot.childNodes.length, 1);
  assert.equal(liveRoot.childNodes[0], liveScrollWrap);
  assert.equal(liveScrollWrap.movedCount, 0);
});

test("DeferredStateQueue prevents stale composition resurrection and optimistic click rollback", () => {
  const q = new DeferredStateQueue();

  // Case 1: Poll #1 deferred while composing Pinyin, then abandoned and Poll #2 renders normally.
  const seq1 = q.allocateSeq();
  q.defer(seq1, { tab: "overview", tick: 1 });
  assert.equal(q.hasPending(), true);

  const seq2 = q.allocateSeq();
  q.markApplied(seq2);
  assert.equal(q.hasPending(), false);
  assert.equal(q.consumeIfFresh(), null);

  // Case 2: Poll #3 deferred during pointerdown on Settings/Tab button; click triggers optimistic mutation.
  const seq3 = q.allocateSeq();
  q.defer(seq3, { tab: "overview", isSettingsOpen: false });
  q.invalidatePendingForOptimisticClick();
  assert.equal(q.consumeIfFresh(), null);

  // Case 3: Poll #4 deferred during scrollbar drag; drag ends with no newer render -> flushes cleanly.
  const seq4 = q.allocateSeq();
  q.defer(seq4, { tab: "sms", tick: 4 });
  const fresh = q.consumeIfFresh();
  assert.deepEqual(fresh, { seq: seq4, state: { tab: "sms", tick: 4 } });
  assert.equal(q.consumeIfFresh(), null);
});

test("sanitizeInputValue preserves password spaces/non-ASCII (strips only CRLF) and restores exact ASCII caret", () => {
  // Password mode (AGENTS.md redline #3): keep leading/trailing spaces & non-ASCII, strip only \r\n.
  const pwd1 = sanitizeInputValue("  pass¥码 123  ", 7, "password");
  assert.equal(pwd1.changed, false);
  assert.equal(pwd1.value, "  pass¥码 123  ");
  assert.equal(pwd1.caret, 7);

  const pwd2 = sanitizeInputValue("  ab\r\ncd  ", 6, "password");
  assert.equal(pwd2.changed, true);
  assert.equal(pwd2.value, "  abcd  ");
  assert.equal(pwd2.caret, 4);

  // ASCII mode: stripped chars AFTER caret must not shift caret leftward!
  const ascii = sanitizeInputValue("192.168。0。1", 7, "ascii");
  assert.equal(ascii.changed, true);
  assert.equal(ascii.value, "192.16801");
  assert.equal(ascii.caret, 7);

  // Stripped chars BEFORE caret shift caret by exact count removed before caret.
  const ascii2 = sanitizeInputValue("192。168。1", 8, "ascii");
  assert.equal(ascii2.value, "1921681");
  assert.equal(ascii2.caret, 6);
});

test("computeSmsCounterLocal matches Rust/Swift UTF-16 70/67/335 rules including CRLF & Emoji surrogate pairs", () => {
  assert.deepEqual(computeSmsCounterLocal(""), {
    codeUnits: 0,
    currentCap: 70,
    parts: 1,
    maxParts: 5,
    isOverLimit: false,
  });
  assert.deepEqual(computeSmsCounterLocal("a".repeat(70)), {
    codeUnits: 70,
    currentCap: 70,
    parts: 1,
    maxParts: 5,
    isOverLimit: false,
  });
  assert.deepEqual(computeSmsCounterLocal("a".repeat(71)), {
    codeUnits: 71,
    currentCap: 134,
    parts: 2,
    maxParts: 5,
    isOverLimit: false,
  });
  assert.deepEqual(computeSmsCounterLocal("a".repeat(335)), {
    codeUnits: 335,
    currentCap: 335,
    parts: 5,
    maxParts: 5,
    isOverLimit: false,
  });
  assert.deepEqual(computeSmsCounterLocal("a".repeat(336)), {
    codeUnits: 336,
    currentCap: 335,
    parts: 6,
    maxParts: 5,
    isOverLimit: true,
  });
  // CRLF and standalone CR normalized to LF (1 unit), Emoji surrogate pair = 2 UTF-16 code units.
  const mixed = computeSmsCounterLocal("你好\r\n😀");
  assert.equal(mixed.codeUnits, 5); // 2 + 1 + 2
  assert.equal(mixed.parts, 1);

  const standaloneCr = computeSmsCounterLocal("a\rb\r\nc");
  assert.equal(standaloneCr.codeUnits, 5); // a + \n + b + \n + c
  assert.equal(standaloneCr.parts, 1);
});

test("SettingsView format parity, strict hex guard, password attr secrecy, and CSS paint guards", () => {
  assert.equal(formatModelFirmwareText(null), "未连接");
  assert.equal(
    formatModelFirmwareText({ modelName: "", deviceDisplayName: "", firmwareVersion: "" }),
    "未连接",
  );
  assert.equal(
    formatModelFirmwareText({ modelName: "", deviceDisplayName: "", firmwareVersion: "BD_V1.0.2" }),
    "BD_V1.0.2",
  );
  assert.equal(
    formatModelFirmwareText({ modelName: "F50 Pro", deviceDisplayName: "F50 Pro", firmwareVersion: "" }),
    "F50 Pro",
  );
  assert.equal(
    formatModelFirmwareText({ modelName: "MU3356", deviceDisplayName: "F50 Pro", firmwareVersion: "CR_V1.0" }),
    "MU3356 · CR_V1.0",
  );

  assert.equal(sanitizeStrictHex("#4f46e5"), "#4F46E5");
  assert.equal(sanitizeStrictHex("0ea5e9"), "#0EA5E9");
  assert.equal(sanitizeStrictHex("#4F46E5;background:url(x)"), null);
  assert.equal(sanitizeStrictHex("red"), null);

  const settingsTs = fs.readFileSync(
    path.join(rootDir, "src/views/SettingsView.ts"),
    "utf8",
  );
  const chromeTs = fs.readFileSync(
    path.join(rootDir, "src/components/chrome.ts"),
    "utf8",
  );
  const themeCss = fs.readFileSync(
    path.join(rootDir, "src/styles/theme.css"),
    "utf8",
  );

  // Password input never interpolates plaintext `credDraft` into HTML `value=` attribute.
  assert.match(settingsTs, /id="router-cred-input"[\s\S]*?data-no-attr-value="true"/);
  assert.doesNotMatch(settingsTs, /value="\$\{escapeHtml\(ui\.credDraft\)\}"/);
  // Quota inputs grid holds stable `data-key="set-quota-inputs"` across multi-SIM <-> single-SIM morphs.
  assert.match(settingsTs, /data-key="set-quota-inputs"/);
  // Every `<input>` across SettingsView, DevicesView, and SmsView suppresses native autofill & spellcheck popups,
  // and `webview_tune.rs` disables `ICoreWebView2Settings4` general autofill & password autosave.
  const devicesTs = fs.readFileSync(
    path.join(rootDir, "src/views/DevicesView.ts"),
    "utf8",
  );
  const smsTs = fs.readFileSync(
    path.join(rootDir, "src/views/SmsView.ts"),
    "utf8",
  );
  for (const [label, src] of [
    ["SettingsView.ts", settingsTs],
    ["DevicesView.ts", devicesTs],
    ["SmsView.ts", smsTs],
  ]) {
    const inputTags = src.match(/<input\b[\s\S]*?\/>/g) ?? [];
    assert.ok(inputTags.length > 0, `${label} should contain <input> elements`);
    for (const tag of inputTags) {
      assert.match(tag, /autocomplete="off"/, `${label} <input> missing autocomplete="off": ${tag}`);
      assert.match(tag, /spellcheck="false"/, `${label} <input> missing spellcheck="false": ${tag}`);
    }
  }
  const webviewTuneRs = fs.readFileSync(
    path.join(rootDir, "src-tauri/src/win_platform/webview_tune.rs"),
    "utf8",
  );
  assert.match(webviewTuneRs, /cast::<ICoreWebView2Settings4>\(\)/);
  assert.match(webviewTuneRs, /SetIsGeneralAutofillEnabled\(false\)/);
  assert.match(webviewTuneRs, /SetIsPasswordAutosaveEnabled\(false\)/);
  // Refresh SVG stays mounted across morphs without `spinDelayStyle` hack.
  assert.doesNotMatch(chromeTs, /spinDelayStyle/);
  // Compositor-only scrollbar `will-change` and no `filter: brightness(...)` button hover churn.
  assert.doesNotMatch(themeCss, /will-change:\s*transform,\s*height/);
  assert.match(themeCss, /will-change:\s*transform;/);
  assert.doesNotMatch(themeCss, /filter:\s*brightness\(/);

  // Feedback email row sits directly beneath "适配状态" and above "开源仓库",
  // shows address + "复制邮箱" chip without `mailto:`, and delegates `copy-feedback-email`
  // to existing `HostIpc.copyText(..., "已复制反馈邮箱")`.
  assert.match(settingsTs, /export const FEEDBACK_EMAIL = "adsyousb@163\.com";/);
  assert.doesNotMatch(settingsTs, /mailto:/i);
  assert.match(
    settingsTs,
    /适配状态[\s\S]*?问题反馈[\s\S]*?escapeHtml\(FEEDBACK_EMAIL\)[\s\S]*?class="btn btn-canvas btn-canvas-accent btn-repo-chip"[\s\S]*?data-action="copy-feedback-email"[\s\S]*?title="复制反馈邮箱，反馈问题或新机型适配建议时可附带上方脱敏快照"[\s\S]*?>复制邮箱<\/button>[\s\S]*?开源仓库/,
  );
  const mainTs = fs.readFileSync(path.join(rootDir, "src/main.ts"), "utf8");
  assert.match(
    mainTs,
    /case "copy-feedback-email":\s*void HostIpc\.copyText\(FEEDBACK_EMAIL,\s*"已复制反馈邮箱"\);\s*break;/,
  );
});

test("SmsDraftSyncController prevents mid-flight overwrite/truncation and orders flush before sendSms", async () => {
  const ctrl = new SmsDraftSyncController();
  const live = { isDirty: false, recipient: "10086", body: "" };
  const syncedHistory = [];
  const ipcCalls = [];

  // 1. User types "hello" and flush #1 starts (still in-flight).
  live.body = "hello";
  live.isDirty = true;
  ctrl.noteEdit();

  let resolveIpc1;
  const sendUpdate = (rcpt, body) => {
    ipcCalls.push({ rcpt, body });
    if (ipcCalls.length === 1) {
      return new Promise((res) => {
        resolveIpc1 = () => res(computeSmsCounterLocal(body));
      });
    }
    return Promise.resolve(computeSmsCounterLocal(body));
  };

  const p1 = ctrl.flushNow(
    () => ({ ...live }),
    sendUpdate,
    (rcpt, body, counter) => {
      live.isDirty = false;
      syncedHistory.push({ rcpt, body, units: counter.codeUnits });
    },
  );
  assert.equal(ipcCalls.length, 1);

  // 2. While IPC #1 is in-flight, user keeps typing "!" -> "hello!".
  live.body = "hello!";
  live.isDirty = true;
  ctrl.noteEdit();

  // 3. IPC #1 resolves late -> MUST NOT clear isDirty or overwrite with stale "hello".
  resolveIpc1();
  await p1;
  assert.equal(live.isDirty, true);
  assert.equal(live.body, "hello!");
  assert.equal(syncedHistory.length, 0);

  // 4. Subsequent flush (e.g. awaited before sendSms) persists "hello!" cleanly and clears isDirty.
  await ctrl.flushNow(
    () => ({ ...live }),
    sendUpdate,
    (rcpt, body, counter) => {
      live.isDirty = false;
      syncedHistory.push({ rcpt, body, units: counter.codeUnits });
    },
  );
  assert.equal(ipcCalls.length, 2);
  assert.deepEqual(ipcCalls[1], { rcpt: "10086", body: "hello!" });
  assert.equal(live.isDirty, false);
  assert.deepEqual(syncedHistory, [{ rcpt: "10086", body: "hello!", units: 6 }]);
});

test("IPC ordering, DTO-dedup local renderApp(), and window.blur composing cleanup guards", () => {
  const mainTs = fs.readFileSync(path.join(rootDir, "src/main.ts"), "utf8");
  const inputsTs = fs.readFileSync(
    path.join(rootDir, "src/components/inputs.ts"),
    "utf8",
  );

  // 1. `openSettingsWithFreshDrafts` dispatches `setSettingsOpen(true)` BEFORE `renderApp()`.
  const openSettingsFn = mainTs.match(
    /function openSettingsWithFreshDrafts\(\): void \{[\s\S]*?\n\}/,
  );
  assert.ok(openSettingsFn, "openSettingsWithFreshDrafts found");
  assert.match(
    openSettingsFn[0],
    /void HostIpc\.setSettingsOpen\(true\);[\s\S]*?renderApp\(\);/,
  );

  // 2. `confirm-send-sms` awaits `flushSmsDraftSyncNow()` BEFORE `HostIpc.sendSms`.
  const confirmSendCase = mainTs.match(
    /case "confirm-send-sms": \{[\s\S]*?\n    \}/,
  );
  assert.ok(confirmSendCase, "confirm-send-sms case found");
  assert.match(confirmSendCase[0], /await flushSmsDraftSyncNow\(\);[\s\S]*?await HostIpc\.sendSms\(/);

  // 3. All 8 local-UI actions re-render even when backend DTO deduplicates identical state.
  for (const action of [
    "select-preset-accent",
    "pick-inline-hex",
    "apply-custom-hex",
    "confirm-calibrate",
    "zero-reset-step",
    "dismiss-traffic-gap",
    "confirm-clear-cred",
    "confirm-sim-switch",
    "mark-all-sms-read",
  ]) {
    const rx = new RegExp(`case "${action}":[\\s\\S]*?break;`);
    const m = mainTs.match(rx);
    assert.ok(m, `case "${action}" found`);
    assert.match(m[0], /renderApp\(\);/, `case "${action}" must call renderApp()`);
  }

  // 4. `window.blur` in `inputs.ts` clears `composingElements` and invokes `onCompositionSettled`.
  const blurBlock = inputsTs.match(
    /window\.addEventListener\("blur", \(\) => \{[\s\S]*?\n  \}\);/,
  );
  assert.ok(blurBlock, "window blur listener found");
  assert.match(blurBlock[0], /composingElements\.delete\(/);
  assert.match(blurBlock[0], /onCompositionSettled\?\.\(\);/);

  // 5. Scheme B inline traffic-gap pill & Settings jump ordering guard
  const overviewTs = fs.readFileSync(
    path.join(rootDir, "src/views/OverviewView.ts"),
    "utf8",
  );
  const settingsTs = fs.readFileSync(
    path.join(rootDir, "src/views/SettingsView.ts"),
    "utf8",
  );
  assert.match(overviewTs, /class="traffic-gap-pill"/);
  assert.match(overviewTs, /data-action="open-settings-calibrate"/);
  assert.match(overviewTs, /随身 Wi-Fi/);
  assert.match(settingsTs, /class="settings-gap-banner"/);
  assert.match(settingsTs, /随身 Wi-Fi/);
  assert.doesNotMatch(settingsTs, /-webkit-line-clamp/);

  // 6. Capped release-notes overlay scroll box invariants:
  //    - Uses `renderMagpieScroll` with flush `<div class="release-notes-body">${escapeHtml(notesText)}</div>` (no pre-wrap whitespace bloat)
  //    - Overrides nested `.magpie-scroll` to `max-height: 124px` and `overscroll-behavior: auto` so wheel events chain to SettingsView at boundaries
  //    - `scrollbar.ts` resolves rail/scroller strictly via `:scope >` so nested `.magpie-scroll-wrap` never collides with outer Settings scroll
  const themeCss = fs.readFileSync(
    path.join(rootDir, "src/styles/theme.css"),
    "utf8",
  );
  const scrollbarTs = fs.readFileSync(
    path.join(rootDir, "src/components/scrollbar.ts"),
    "utf8",
  );
  assert.match(
    settingsTs,
    /<div class="release-notes-body">\$\{escapeHtml\(notesText\)\}<\/div>/,
  );
  assert.doesNotMatch(settingsTs, /class="release-notes-body">\s+\$\{/);
  assert.match(
    themeCss,
    /\.release-notes-box\s+\.magpie-scroll\s*\{[^}]*max-height:\s*124px;[^}]*overscroll-behavior:\s*auto;/,
  );
  assert.match(scrollbarTs, /:scope > \.magpie-scrollbar-rail/);
  assert.match(scrollbarTs, /:scope > \.magpie-scroll/);

  const openCalibCase = mainTs.match(
    /case "open-settings-calibrate": \{[\s\S]*?break;\s*\}/,
  );
  assert.ok(openCalibCase, "open-settings-calibrate case found");
  assert.match(
    openCalibCase[0],
    /openSettingsWithFreshDrafts\(\);[\s\S]*?settingsUi\.selectedQuotaSim\s*=\s*targetCard;[\s\S]*?settingsUi\.isCalibrateOpen\s*=\s*true;[\s\S]*?renderApp\(\);/,
  );

  // 7. Software update card exposes `重新检查` (`data-action="check-updates"`) in BOTH `available` and `failed` states
  //    so users are never trapped on a stale discovered release when a newer version is published.
  const availableBlock = settingsTs.match(
    /else if \(up\.kind === "available" && up\.release\) \{[\s\S]*?else if \(up\.kind === "downloading"/,
  );
  assert.ok(availableBlock, "available update block found");
  assert.match(availableBlock[0], /data-action="check-updates"[^>]*>重新检查<\/button>/);

  const failedBlock = settingsTs.match(
    /else if \(up\.kind === "failed"\) \{[\s\S]*?return `/,
  );
  assert.ok(failedBlock, "failed update block found");
  assert.match(failedBlock[0], /data-action="check-updates"[\s\S]*?重新检查/);
  assert.doesNotMatch(failedBlock[0], /:\s*!hasRel\s*\?[\s\S]*?data-action="check-updates"/);

  // 8. Inline read-auth prompt banner (`MU3353` partial read lock) renders between segmented tabs
  //    and `<main class="shell-body">`, escapes `readAuthErrorMessage`, and wires `去设置 ›` to `open-settings`.
  const chromeTs = fs.readFileSync(
    path.join(rootDir, "src/components/chrome.ts"),
    "utf8",
  );
  assert.match(
    mainTs,
    /\$\{showTabs \? renderSegmentedTabBar\(state\) : ""\}\s*\$\{showTabs \? renderInlineReadAuthBanner\(state\) : ""\}\s*<main class="shell-body"/,
  );
  assert.match(chromeTs, /export function renderInlineReadAuthBanner\(/);
  assert.match(chromeTs, /data-key="read-auth-inline"/);
  assert.match(chromeTs, /escapeHtml\(readAuthMsg\)/);
  assert.match(chromeTs, /data-action="open-settings"[\s\S]*?>去设置 ›<\/button>/);
  assert.match(themeCss, /\.read-auth-inline-banner\s*\{/);

  assert.equal(renderInlineReadAuthBanner({ snapshot: null }), "");
  assert.equal(
    renderInlineReadAuthBanner({ snapshot: { readAuthErrorMessage: "   " } }),
    "",
  );
  const bannerHtml = renderInlineReadAuthBanner({
    snapshot: {
      readAuthErrorMessage: "焕新版 F50 Pro 需在设置页填写后台管理密码 <script>",
    },
  });
  assert.match(bannerHtml, /data-key="read-auth-inline"/);
  assert.match(bannerHtml, /&lt;script&gt;/);
  assert.doesNotMatch(bannerHtml, /<script>/);
  assert.match(bannerHtml, /data-action="open-settings"[\s\S]*?>去设置 ›<\/button>/);
});

test("Windows Accessibility TextScaleFactor flyout sizing and fluid viewport root guards", () => {
  const themeCss = fs.readFileSync(
    path.join(rootDir, "src/styles/theme.css"),
    "utf8",
  );
  const trayFlyoutRs = fs.readFileSync(
    path.join(rootDir, "src-tauri/src/win_platform/tray_flyout.rs"),
    "utf8",
  );

  // 1. Root containers (`html, body`, `#app`, `.shell-root`) must fill `100%` of the WebView2
  //    viewport instead of hardcoding `380px × 512px`, preventing right/bottom clipping if
  //    Windows TextScaleFactor or monitor work-area clamping shrinks the CSS viewport.
  const hardcodedRootBox =
    /(?:html,\s*body|#app|\.shell-root)\s*\{[^}]*?(?:width:\s*380px|height:\s*512px)/;
  // Paired positive check proving the regex catches the exact unfixed CSS pattern:
  assert.match("html,\nbody {\n  width: 380px;\n  height: 512px;\n}", hardcodedRootBox);
  assert.doesNotMatch(themeCss, hardcodedRootBox);

  assert.match(
    themeCss,
    /html,\s*body\s*\{[^}]*width:\s*100%;[^}]*height:\s*100%;/,
  );
  assert.match(
    themeCss,
    /#app\s*\{[^}]*width:\s*100%;[^}]*height:\s*100%;/,
  );
  assert.match(
    themeCss,
    /\.shell-root\s*\{[^}]*width:\s*100%;[^}]*height:\s*100%;/,
  );

  // 2. `tray_flyout.rs` must read `HKCU\Software\Microsoft\Accessibility\TextScaleFactor`
  //    and size the flyout with `compute_flyout_physical_size` (multiplying `dpi_scale * text_scale`
  //    and clamping strictly inside `work` bounds), rather than ignoring TextScaleFactor.
  const dpiOnlyFlyoutSize =
    /let flyout_w = \(FLYOUT_LOGICAL_WIDTH \* scale\)\.round\(\) as i32;/;
  assert.match(
    "let flyout_w = (FLYOUT_LOGICAL_WIDTH * scale).round() as i32;",
    dpiOnlyFlyoutSize,
  );
  assert.doesNotMatch(trayFlyoutRs, dpiOnlyFlyoutSize);
  assert.match(trayFlyoutRs, /Software\\Microsoft\\Accessibility/);
  assert.match(trayFlyoutRs, /"TextScaleFactor"/);
  assert.match(trayFlyoutRs, /normalize_windows_text_scale_percent\(/);
  assert.match(trayFlyoutRs, /compute_flyout_physical_size\(/);
});
