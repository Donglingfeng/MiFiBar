import { escapeHtml, renderBottomStatusBar, renderToastOverlay } from "../components/chrome";
import { renderMagpieScroll } from "../components/scrollbar";
import {
  formatModelFirmwareText,
  sanitizeStrictHex,
} from "../components/settingsFormat";
import type {
  AppAppearance,
  AppViewStateDto,
  PresetAccent,
  SimCardRaw,
} from "../types";

export const FEEDBACK_EMAIL = "adsyousb@163.com";

export interface SettingsUiState {
  isCustomColorOpen: boolean;
  customHexDraft: string;
  customHexInvalid: boolean;

  selectedQuotaSim: SimCardRaw | null;
  quotaGbDraft: string;
  resetDayDraft: string;
  isQuotaDraftInitializedForSim: SimCardRaw | null;
  isCalibrateOpen: boolean;
  calibrateGbDraft: string;
  isConfirmingZeroReset: boolean;

  gatewayIpDraft: string;
  isGatewayDraftInitialized: boolean;
  credDraft: string;
  isCredVisible: boolean;
  isTestingConnection: boolean;
  hasSavedCredForDraftIp: boolean;
  isConfirmingClearCred: boolean;
}

const PRESET_SWATCHES: Array<{
  key: PresetAccent;
  title: string;
  lightHex: string;
  darkHex: string;
}> = [
  { key: "indigo", title: "靛蓝紫", lightHex: "#4F46E5", darkHex: "#6366F1" },
  { key: "blue", title: "科技蓝", lightHex: "#2563EB", darkHex: "#3B82F6" },
  { key: "teal", title: "青绿", lightHex: "#0D9488", darkHex: "#14B8A6" },
  { key: "green", title: "翡翠绿", lightHex: "#16A34A", darkHex: "#22C55E" },
  { key: "orange", title: "暖橙", lightHex: "#EA580C", darkHex: "#F97316" },
  { key: "pink", title: "玫红", lightHex: "#DB2777", darkHex: "#EC4899" },
  { key: "slate", title: "石墨灰", lightHex: "#4B5563", darkHex: "#9CA3AF" },
];

const INLINE_PALETTE_HEXES = [
  "#6366F1",
  "#3B82F6",
  "#0EA5E9",
  "#06B6D4",
  "#10B981",
  "#84CC16",
  "#F59E0B",
  "#EF4444",
  "#EC4899",
  "#8B5CF6",
];

function formatDraftQuota(gb: number): string {
  if (gb <= 0) return "0";
  return Math.abs(Math.round(gb) - gb) < 0.001 ? gb.toFixed(0) : gb.toFixed(1);
}

function normalizeHexPreview(raw: string, fallback: string): string {
  return sanitizeStrictHex(raw) ?? sanitizeStrictHex(fallback) ?? "#4F46E5";
}

function renderEyeSvg(visible: boolean): string {
  if (visible) {
    return `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path d="M2.2 2.2L13.8 13.8M6.6 6.66A1.95 1.95 0 0 0 9.34 9.4M3.7 4.9C2.5 5.82 1.65 7.05 1.35 8c.68 2.15 3.12 4.35 6.65 4.35 1.18 0 2.25-.26 3.18-.7M6.3 3.76c.54-.1 1.11-.16 1.7-.16 3.53 0 5.97 2.2 6.65 4.4-.24.76-.8 1.68-1.64 2.5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>`;
  }
  return `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true">
    <path d="M1.35 8C2.03 5.85 4.47 3.65 8 3.65S13.97 5.85 14.65 8c-.68 2.15-3.12 4.35-6.65 4.35S2.03 10.15 1.35 8Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/>
    <circle cx="8" cy="8" r="2.05" stroke="currentColor" stroke-width="1.35"/>
  </svg>`;
}

export function syncSettingsUiDefaults(
  state: AppViewStateDto,
  ui: SettingsUiState,
): void {
  const validSims = state.cardDetails.map((c) => c.rawValue);
  if (!ui.selectedQuotaSim || !validSims.includes(ui.selectedQuotaSim)) {
    ui.selectedQuotaSim = validSims.includes(state.preferredQuotaSim)
      ? state.preferredQuotaSim
      : (validSims[0] ?? "11");
  }
  const activeSlot =
    state.cardDetails.find((c) => c.rawValue === ui.selectedQuotaSim) ??
    state.cardDetails[0];
  if (activeSlot && ui.isQuotaDraftInitializedForSim !== activeSlot.rawValue) {
    ui.quotaGbDraft = formatDraftQuota(activeSlot.traffic.quotaGB);
    ui.resetDayDraft = String(activeSlot.traffic.resetDay);
    ui.calibrateGbDraft = activeSlot.traffic.usedGB.toFixed(2);
    ui.isQuotaDraftInitializedForSim = activeSlot.rawValue;
    ui.isConfirmingZeroReset = false;
  }
  if (!ui.isGatewayDraftInitialized) {
    ui.gatewayIpDraft = state.gatewayIP;
    ui.hasSavedCredForDraftIp = state.hasSavedPassword;
    ui.isGatewayDraftInitialized = true;
  }
  if (!ui.customHexDraft) {
    ui.customHexDraft = state.customAccentHex || state.resolvedAccentHex;
  }
}

function renderUpdateCard(state: AppViewStateDto): string {
  const up = state.updateState;
  let topHtml = "";

  if (up.kind === "idle") {
    topHtml = `
      <div class="card-header-row">
        <div>
          <div class="card-title-medium">软件更新</div>
          <div class="tabular" style="font-size:11px;color:var(--muted);margin-top:2px">当前版本 v${escapeHtml(state.appVersion)}</div>
        </div>
        <button type="button" class="btn btn-card" data-action="check-updates" style="padding:5px 10px;font-size:11.5px;font-weight:400">检查更新</button>
      </div>
    `;
  } else if (up.kind === "checking") {
    topHtml = `
      <div class="card-header-row">
        <div>
          <div class="card-title-medium">软件更新</div>
          <div style="font-size:11px;color:var(--muted);margin-top:2px">正在检查新版本…</div>
        </div>
        <span class="spinner-sm"></span>
      </div>
    `;
  } else if (up.kind === "upToDate") {
    const ver = up.checkedVersion || state.appVersion;
    topHtml = `
      <div class="card-header-row">
        <div>
          <div class="card-title-medium">软件更新</div>
          <div class="tabular" style="font-size:11px;color:var(--green);margin-top:2px">已是最新版本 (v${escapeHtml(ver)})</div>
        </div>
        <button type="button" class="btn btn-card" data-action="check-updates" style="padding:5px 10px;font-size:11.5px;font-weight:400">重新检查</button>
      </div>
    `;
  } else if (up.kind === "available" && up.release) {
    const rel = up.release;
    const notesText = rel.releaseNotes.trim();
    topHtml = `
      <div style="display:flex;flex-direction:column;gap:8px">
        <div class="card-header-row">
          <div style="display:flex;align-items:center;gap:6px;min-width:0">
            <span class="tabular" style="font-size:12px;font-weight:600;color:var(--accent);white-space:nowrap">发现新版本 v${escapeHtml(rel.version)}</span>
            ${rel.isPrerelease ? '<span class="preview-pill">预览版</span>' : ""}
          </div>
          <div style="display:flex;align-items:center;gap:2px;flex-shrink:0">
            <button type="button" class="link-btn" data-action="check-updates" style="font-size:11px;white-space:nowrap">重新检查</button>
            <button type="button" class="link-btn" data-action="open-release-page" data-url="${escapeHtml(rel.htmlUrl)}" style="font-size:11px;white-space:nowrap">发布页 ›</button>
          </div>
        </div>
        ${
          notesText
            ? `<div class="release-notes-box" data-key="set-release-notes:${escapeHtml(rel.version)}">${renderMagpieScroll(`release-notes:${rel.version}`, `<div class="release-notes-body">${escapeHtml(notesText)}</div>`)}</div>`
            : ""
        }
        ${
          !state.canPerformInPlaceUpdate
            ? `<div style="font-size:11px;color:var(--orange)">当前运行目录不支持就地覆盖，请前往发布页下载新版安装包</div>`
            : ""
        }
        <button
          type="button"
          class="btn btn-primary"
          data-action="${state.canPerformInPlaceUpdate ? "install-update" : "open-release-page"}"
          data-url="${escapeHtml(rel.htmlUrl)}"
          style="width:100%"
          ${state.canPerformInPlaceUpdate && state.isWriteBusy ? "disabled" : ""}
        >${state.canPerformInPlaceUpdate ? "立即更新并重启" : "前往下载页"}</button>
      </div>
    `;
  } else if (up.kind === "downloading" && up.release) {
    const pct = Math.max(0.04, Math.min(1, up.progress ?? 0));
    const pctText = Math.round((up.progress ?? 0) * 100);
    topHtml = `
      <div style="display:flex;flex-direction:column;gap:8px">
        <div class="card-header-row">
          <span class="tabular" style="font-size:12px;font-weight:500">正在下载 v${escapeHtml(up.release.version)}…</span>
          <span class="tabular" style="font-size:11.5px;font-weight:600;color:var(--accent)">${pctText}%</span>
        </div>
        <div class="progress-track"><div class="progress-fill" style="width:${(pct * 100).toFixed(1)}%"></div></div>
        <div style="display:flex;justify-content:flex-end">
          <button type="button" class="btn btn-card" data-action="cancel-update" style="padding:3.5px 9px;border-radius:6px;font-size:11.5px;font-weight:400">取消下载</button>
        </div>
      </div>
    `;
  } else if (up.kind === "verifying" && up.release) {
    topHtml = `
      <div style="display:flex;align-items:center;gap:8px">
        <span class="spinner-sm"></span>
        <span class="tabular" style="font-size:11.5px;color:var(--text)">正在校验 v${escapeHtml(up.release.version)} 完整性与签名…</span>
      </div>
    `;
  } else if (up.kind === "installing" && up.release) {
    topHtml = `
      <div style="display:flex;align-items:center;gap:8px">
        <span class="spinner-sm"></span>
        <span class="tabular" style="font-size:11.5px;color:var(--text)">正在替换 v${escapeHtml(up.release.version)} 并重启…</span>
      </div>
    `;
  } else if (up.kind === "failed") {
    const hasRel = Boolean(up.release);
    const relUrl = up.release?.htmlUrl ?? "";
    const canRetryInPlace = hasRel && state.canPerformInPlaceUpdate;
    topHtml = `
      <div style="display:flex;flex-direction:column;gap:8px">
        <div class="card-header-row">
          <span class="card-title-medium">软件更新</span>
          ${up.release ? `<span class="tabular" style="font-size:11px;color:var(--muted)">目标 v${escapeHtml(up.release.version)}</span>` : ""}
        </div>
        <div class="inline-banner warn">${escapeHtml(up.message || "检查更新失败")}</div>
        <div style="display:flex;gap:8px;justify-content:flex-start;flex-wrap:wrap">
          ${
            canRetryInPlace
              ? `<button type="button" class="btn btn-primary" data-action="install-update" style="padding:4px 10px;font-size:11.5px" ${state.isWriteBusy ? "disabled" : ""}>重试更新</button>`
              : ""
          }
          <button type="button" class="btn btn-card" data-action="check-updates" style="padding:4px 10px;font-size:11.5px;font-weight:${hasRel ? "400" : "500"}">${hasRel ? "重新检查" : "重试检查"}</button>
          <button type="button" class="btn btn-card" data-action="open-release-page" data-url="${escapeHtml(relUrl)}" style="padding:4px 10px;font-size:11.5px;font-weight:400">浏览器下载</button>
        </div>
      </div>
    `;
  }

  return `
    <section class="magpie-card card-pad settings-card-col" data-key="set-update">
      ${topHtml}
      <div class="hairline-divider"></div>
      <div style="display:flex;flex-direction:column;gap:3px">
        <div class="card-header-row">
          <span class="card-title-medium">自动检查更新</span>
          <button
            type="button"
            class="toggle-switch ${state.autoCheckUpdates ? "on" : ""}"
            data-action="toggle-auto-check-updates"
            aria-pressed="${state.autoCheckUpdates}"
          ></button>
        </div>
        <div class="settings-sub-hint">开启后在每次启动应用时及每 24 小时静默检查新版本</div>
      </div>
      <div class="hairline-divider"></div>
      <div style="display:flex;flex-direction:column;gap:3px">
        <div class="card-header-row">
          <span class="card-title-medium">接收预览版更新</span>
          <button
            type="button"
            class="toggle-switch ${state.includePrereleaseUpdates ? "on" : ""}"
            data-action="toggle-prerelease-updates"
            aria-pressed="${state.includePrereleaseUpdates}"
          ></button>
        </div>
        <div class="settings-sub-hint">开启后可提前接收新功能与新机型适配的预发布版本</div>
      </div>
    </section>
  `;
}

export function renderSettingsView(
  state: AppViewStateDto,
  ui: SettingsUiState,
): string {
  syncSettingsUiDefaults(state, ui);

  const appearances: Array<{ key: AppAppearance; title: string }> = [
    { key: "system", title: "跟随系统" },
    { key: "light", title: "浅色" },
    { key: "dark", title: "深色" },
  ];

  const presetTitle =
    PRESET_SWATCHES.find((p) => p.key === state.presetAccent)?.title ?? "靛蓝紫";
  const accentLabel = `${state.customAccentHex ? "自定义" : presetTitle} · ${state.resolvedAccentHex.toUpperCase()}`;

  const activeSlot =
    state.cardDetails.find((c) => c.rawValue === ui.selectedQuotaSim) ??
    state.cardDetails[0];
  const slotSummary = activeSlot?.traffic ?? state.activeTraffic;
  const trimmedQuota = ui.quotaGbDraft.trim();
  const parsedQuota = trimmedQuota === "" ? 0 : Number(trimmedQuota);
  const trimmedDay = ui.resetDayDraft.trim();
  const parsedDay = trimmedDay === "" ? 1 : Number(trimmedDay);
  const isQuotaDirty =
    !Number.isFinite(parsedQuota) ||
    !Number.isInteger(parsedDay) ||
    Math.abs(parsedQuota - slotSummary.quotaGB) >= 0.005 ||
    parsedDay !== slotSummary.resetDay;

  const snap = state.snapshot;
  const credLabel = snap?.requiresAuthForRead
    ? "后台管理密码（存系统凭据管理器，读取状态与写操作均需使用）"
    : "后台管理密码（存系统凭据管理器，仅写操作时使用）";
  const credPlaceholder = ui.hasSavedCredForDraftIp
    ? "已保存密码（留空则沿用已存密码）"
    : "输入路由器后台管理密码";
  const showExperimentalRow =
    snap?.writeSupportTier === "unverifiedReadOnly" ||
    state.allowUnverifiedZteWrites;
  const isConnBusy = state.isWriteBusy || ui.isTestingConnection;

  const modelFwText = formatModelFirmwareText(snap);

  let profileDotColor = "var(--subtle)";
  let profileTextColor = "var(--muted)";
  let profileLabel = "待连接识别";
  if (snap) {
    if (snap.isLockedAwaitingReadPassword) {
      profileDotColor = "var(--orange)";
      profileTextColor = "var(--orange)";
      profileLabel = `${snap.deviceDisplayName || "中兴设备"} · 待解锁`;
    } else if (snap.writeSupportTier === "unverifiedReadOnly") {
      profileDotColor = "var(--orange)";
      profileTextColor = state.isOnline ? "var(--orange)" : "var(--muted)";
      profileLabel = state.allowUnverifiedZteWrites
        ? "通用模式 · 实验写"
        : "通用模式 · 只读";
    } else {
      profileDotColor = state.isOnline ? "var(--green)" : "var(--subtle)";
      profileTextColor = "var(--muted)";
      profileLabel = `${snap.deviceDisplayName} · 已认证`;
    }
  }

  const safeCustomHex = sanitizeStrictHex(state.customAccentHex);
  const previewCustomHex = normalizeHexPreview(
    ui.customHexDraft,
    state.resolvedAccentHex,
  );

  const settingsStackHtml = `
    <div class="settings-stack">
      <!-- Card 1: Appearance & Accent -->
      <section class="magpie-card" data-key="set-appearance">
        <div style="padding:10px 14px" class="card-header-row">
          <span class="card-title-medium">外观</span>
          <div class="mini-segmented">
            ${appearances
              .map(
                (a) =>
                  `<button type="button" class="mini-seg-btn ${state.appearance === a.key ? "active" : ""}" data-action="set-appearance" data-mode="${a.key}">${a.title}</button>`,
              )
              .join("")}
          </div>
        </div>
        <div class="hairline-divider"></div>
        <div style="padding:10px 14px">
          <div class="card-header-row">
            <span class="card-title-medium">强调色</span>
            <span class="mono" style="font-size:11.5px;color:var(--muted)">${escapeHtml(accentLabel)}</span>
          </div>
          <div class="swatch-row">
            ${PRESET_SWATCHES.map((sw) => {
              const hex = state.effectiveDark ? sw.darkHex : sw.lightHex;
              const selected = !state.customAccentHex && state.presetAccent === sw.key;
              return `<button type="button" class="swatch-btn ${selected ? "selected" : ""}" style="--swatch-ring:${hex}" data-action="select-preset-accent" data-accent="${sw.key}" title="${sw.title}">
                        <span class="swatch-dot" style="background:${hex}"></span>
                      </button>`;
            }).join("")}
            <button
              type="button"
              class="swatch-btn ${safeCustomHex ? "selected" : ""}"
              style="--swatch-ring:${safeCustomHex || "var(--accent)"}"
              data-action="toggle-custom-color"
              title="自定义强调色"
            >
              <span
                class="swatch-dot"
                style="background:${safeCustomHex || "var(--canvas)"};border:1px solid var(--border);color:${safeCustomHex ? "var(--on-accent)" : "var(--muted)"}"
              >+</span>
            </button>
          </div>

          ${
            ui.isCustomColorOpen
              ? `<div class="sub-panel" data-key="set-custom-color" style="margin-top:8px">
                   <div style="display:flex;justify-content:space-between;align-items:center">
                     ${INLINE_PALETTE_HEXES.map((hex) => {
                       const isPicked = previewCustomHex.toUpperCase() === hex.toUpperCase();
                       return `<button type="button" class="swatch-btn" style="width:20px;height:20px" data-action="pick-inline-hex" data-hex="${hex}" title="预设色值 ${hex}">
                                 <span class="swatch-dot" style="width:15px;height:15px;background:${hex};${isPicked ? "box-shadow:0 0 0 1px var(--canvas),0 0 0 2.5px var(--text)" : ""}"></span>
                               </button>`;
                     }).join("")}
                   </div>
                   <div style="display:flex;align-items:center;gap:6px">
                     <span style="width:16px;height:16px;border-radius:50%;background:${previewCustomHex};border:1px solid var(--border);flex-shrink:0"></span>
                     <div class="input-box compact" style="flex:1">
                       <input
                         id="custom-hex-input"
                         type="text"
                         class="magpie-input mono"
                         data-ascii="true"
                         data-field="custom-hex"
                         data-submit-action="apply-custom-hex"
                         autocomplete="off"
                         spellcheck="false"
                         maxlength="9"
                         placeholder="#4F46E5"
                         value="${escapeHtml(ui.customHexDraft)}"
                       />
                     </div>
                     <button type="button" class="btn btn-primary" data-action="apply-custom-hex" style="padding:5px 10px;border-radius:6px;font-size:11.5px">应用</button>
                   </div>
                   ${
                     ui.customHexInvalid
                       ? `<div style="font-size:11px;color:var(--red)">请输入 6 位十六进制色值（如 #4F46E5）</div>`
                       : ""
                   }
                 </div>`
              : ""
          }
        </div>
      </section>

      <!-- Card 2: Local Quota & Traffic Calibration -->
      <section class="magpie-card card-pad settings-card-col" data-key="set-quota">
        <div class="card-header-row">
          <span class="card-title-medium">${state.cardDetails.length > 1 ? "本地套餐与流量（按卡独立保存）" : "本地套餐与流量"}</span>
          <span class="tabular" style="font-size:11.5px;color:var(--muted)">已用 ${slotSummary.usedGB.toFixed(2)} GB</span>
        </div>

        ${
          state.cardDetails.length > 1
            ? `<div class="mini-segmented" data-key="set-quota-sims" style="display:flex;width:100%">
                 ${state.cardDetails
                   .map(
                     (c) =>
                       `<button type="button" class="mini-seg-btn ${c.rawValue === activeSlot?.rawValue ? "active" : ""}" data-key="qsim:${c.rawValue}" style="flex:1;padding:3.5px 4px;font-size:11px;display:inline-flex;align-items:center;justify-content:center;gap:3px" data-action="select-quota-sim" data-card="${c.rawValue}"><span>${escapeHtml(c.shortTitle)}</span>${c.traffic.hasPossibleGap ? `<span class="traffic-gap-dot"></span>` : ""}</button>`,
                   )
                   .join("")}
               </div>`
            : ""
        }

        ${
          slotSummary.hasPossibleGap
            ? `<div class="settings-gap-banner" data-key="set-traffic-gap">
                 <span class="traffic-gap-dot" style="width:5.5px;height:5.5px"></span>
                 <span style="flex:1;min-width:0">${escapeHtml(slotSummary.gapNoticeText || "检测到随身 Wi-Fi 曾重启，离线期间流量可能漏记")}</span>
                 <button type="button" class="settings-gap-ignore" data-action="dismiss-traffic-gap" data-card="${escapeHtml(activeSlot?.rawValue || state.preferredQuotaSim)}">忽略</button>
               </div>`
            : ""
        }

        <div data-key="set-quota-inputs" style="display:grid;grid-template-columns:1fr 1fr;gap:8px">
          <div class="settings-field-col">
            <label class="settings-field-label" for="quota-gb-input">月套餐总额 (GB)</label>
            <div class="input-box">
              <input
                id="quota-gb-input"
                type="text"
                class="magpie-input mono"
                data-ascii="true"
                data-field="quota-gb"
                data-submit-action="save-quota"
                autocomplete="off"
                spellcheck="false"
                placeholder="0 为不限"
                value="${escapeHtml(ui.quotaGbDraft)}"
              />
            </div>
          </div>
          <div class="settings-field-col">
            <label class="settings-field-label" for="reset-day-input">每月清零日 (1~28)</label>
            <div class="input-box">
              <input
                id="reset-day-input"
                type="text"
                class="magpie-input mono"
                data-ascii="true"
                data-field="reset-day"
                data-submit-action="save-quota"
                autocomplete="off"
                spellcheck="false"
                placeholder="默认 1 (1~28)"
                value="${escapeHtml(ui.resetDayDraft)}"
              />
            </div>
          </div>
        </div>

        <div style="display:flex;gap:8px">
          <button
            type="button"
            class="btn ${isQuotaDirty ? "btn-primary" : "btn-canvas"}"
            data-action="save-quota"
            style="flex:1;${isQuotaDirty ? "" : "color:var(--muted)"}"
          >${isQuotaDirty ? "保存套餐更改" : "已同步本地套餐"}</button>
          <button type="button" class="btn btn-card" data-action="toggle-calibrate" style="font-weight:400">${ui.isCalibrateOpen ? "收起校准" : "校准/归零"}</button>
        </div>

        ${
          ui.isCalibrateOpen
            ? `<div class="sub-panel" data-key="set-calibrate">
                 <div style="display:flex;gap:6px;align-items:center">
                   <div class="input-box compact" style="flex:1">
                     <input
                       id="calibrate-gb-input"
                       type="text"
                       class="magpie-input mono"
                       data-ascii="true"
                       data-field="calibrate-gb"
                       data-submit-action="confirm-calibrate"
                       autocomplete="off"
                       spellcheck="false"
                       placeholder="校准${activeSlot?.cycleUsedLabel || "本月已用"} (GB)"
                       value="${escapeHtml(ui.calibrateGbDraft)}"
                     />
                   </div>
                   <button type="button" class="btn btn-primary" data-action="confirm-calibrate" style="padding:5px 9px;border-radius:6px;font-size:11.5px">确认校准</button>
                   <button
                     type="button"
                     class="btn ${ui.isConfirmingZeroReset ? "btn-danger-solid" : "btn-danger-soft"}"
                     data-action="zero-reset-step"
                     style="padding:5px 9px;border-radius:6px;font-size:11.5px"
                   >${ui.isConfirmingZeroReset ? "确认归零" : "归零"}</button>
                 </div>
                 <div class="settings-sub-hint">按运营商 1 GB = 1024 MB 换算，仅修改本地统计，不影响网页后台。</div>
               </div>`
            : ""
        }
      </section>

      <!-- Card 3: Router Connection & Credentials -->
      <section class="magpie-card card-pad" data-key="set-conn" style="display:flex;flex-direction:column;gap:8px">
        <div class="card-title-medium">设备连接</div>

        <div class="settings-field-col">
          <label class="settings-field-label" for="gateway-ip-input">局域网网关 IP（仅限私有网段）</label>
          <div class="input-box">
            <input
              id="gateway-ip-input"
              type="text"
              class="magpie-input mono"
              data-ascii="true"
              data-field="gateway-ip"
              data-submit-action="save-and-test-connection"
              autocomplete="off"
              spellcheck="false"
              placeholder="192.168.0.1"
              value="${escapeHtml(ui.gatewayIpDraft)}"
            />
          </div>
        </div>

        <div class="settings-field-col">
          <label class="settings-field-label" for="router-cred-input">${credLabel}</label>
          <div class="input-box">
            <input
              id="router-cred-input"
              type="${ui.isCredVisible ? "text" : "password"}"
              class="magpie-input ${ui.isCredVisible ? "mono" : ""}"
              data-ascii="true"
              data-field="router-cred"
              data-no-attr-value="true"
              data-submit-action="save-and-test-connection"
              autocomplete="off"
              spellcheck="false"
              placeholder="${credPlaceholder}"
            />
            <button
              type="button"
              style="width:28px;height:26px;margin-right:2px;border:none;background:transparent;color:var(--muted);display:inline-flex;align-items:center;justify-content:center;cursor:pointer;flex-shrink:0"
              data-action="toggle-cred-visible"
              title="${ui.isCredVisible ? "隐藏密码" : "显示密码"}"
            >${renderEyeSvg(ui.isCredVisible)}</button>
          </div>
        </div>

        ${
          showExperimentalRow
            ? `<div class="sub-panel" data-key="set-experimental" style="gap:3px">
                 <div class="card-header-row">
                   <span style="font-size:11.5px;font-weight:500;color:var(--text)">允许未认证中兴机型执行写操作（实验性）</span>
                   <button
                     type="button"
                     class="toggle-switch ${state.allowUnverifiedZteWrites ? "on" : ""}"
                     data-action="toggle-experimental-writes"
                     aria-pressed="${state.allowUnverifiedZteWrites}"
                   ></button>
                 </div>
                 <div style="font-size:10.5px;color:var(--muted)">开启后尝试使用标准 AD 签名执行切卡、短信与设备管理</div>
               </div>`
            : ""
        }

        ${
          state.connectionFeedbackText
            ? `<div class="inline-banner ${state.connectionFeedbackIsError ? "error" : "success"}" data-key="set-conn-feedback" style="align-items:flex-start">
                 ${
                   state.connectionFeedbackIsError
                     ? `<svg width="12" height="12" viewBox="0 0 16 16" fill="currentColor" style="flex-shrink:0;margin-top:2px" aria-hidden="true"><path d="M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Zm0 3.2a.7.7 0 0 1 .7.7v3.1a.7.7 0 0 1-1.4 0V5.4a.7.7 0 0 1 .7-.7Zm0 6.8a.8.8 0 1 1 0-1.6.8.8 0 0 1 0 1.6Z"/></svg>`
                     : `<svg width="12" height="12" viewBox="0 0 16 16" fill="currentColor" style="color:var(--green);flex-shrink:0;margin-top:2px" aria-hidden="true"><path d="M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Zm3.03 4.72a.68.68 0 0 1 0 .96l-3.6 3.6a.68.68 0 0 1-.96 0L4.77 9.08a.68.68 0 1 1 .96-.96l1.22 1.22 3.12-3.12a.68.68 0 0 1 .96 0Z"/></svg>`
                 }
                 <span>${escapeHtml(state.connectionFeedbackText)}</span>
               </div>`
            : ""
        }

        <div style="display:flex;align-items:center;justify-content:space-between;margin-top:2px">
          <div>
            ${
              ui.isConfirmingClearCred
                ? `<div style="display:flex;gap:4px">
                     <button type="button" class="btn btn-ghost" data-action="cancel-clear-cred">取消</button>
                     <button type="button" class="btn btn-ghost-danger" data-action="confirm-clear-cred" style="font-weight:600" ${isConnBusy ? "disabled" : ""}>确认清除</button>
                   </div>`
                : `<button
                     type="button"
                     class="btn btn-ghost-danger"
                     data-action="prompt-clear-cred"
                     style="font-weight:400"
                     ${!ui.hasSavedCredForDraftIp || isConnBusy ? "disabled" : ""}
                   >清除密码</button>`
            }
          </div>
          <button
            type="button"
            class="btn btn-primary"
            data-action="save-and-test-connection"
            style="padding:5px 12px"
            ${isConnBusy ? "disabled" : ""}
          >${isConnBusy ? "验证中…" : "保存并测试"}</button>
        </div>
      </section>

      <!-- Card 4: System Preferences -->
      <section class="magpie-card card-pad" data-key="set-sys" style="display:flex;flex-direction:column;gap:10px">
        <div class="card-header-row">
          <span class="card-title-medium">登录时自动启动</span>
          <button
            type="button"
            class="toggle-switch ${state.launchAtLogin ? "on" : ""}"
            data-action="toggle-launch-at-login"
            aria-pressed="${state.launchAtLogin}"
          ></button>
        </div>
        ${
          state.needsLoginItemApproval
            ? `<div class="inline-banner warn" data-key="set-login-banner" style="justify-content:space-between">
                 <div class="row-inline">
                   <svg width="12" height="12" viewBox="0 0 16 16" fill="currentColor" style="color:var(--orange);flex-shrink:0" aria-hidden="true">
                     <path d="M7.13 2.3a1 1 0 0 1 1.74 0l5.4 9.5A1 1 0 0 1 13.4 13.3H2.6a1 1 0 0 1-.87-1.5l5.4-9.5ZM8 5.8a.65.65 0 0 0-.65.65v2.6a.65.65 0 0 0 1.3 0v-2.6A.65.65 0 0 0 8 5.8Zm0 5.6a.75.75 0 1 0 0-1.5.75.75 0 0 0 0 1.5Z"/>
                   </svg>
                   <span>系统「启动应用」中已禁用 MiFiBar 自启</span>
                 </div>
                 <div style="display:flex;align-items:center;gap:6px;flex-shrink:0">
                   <button type="button" class="link-btn" data-action="open-startup-settings">打开设置 ›</button>
                   <button
                     type="button"
                     data-action="dismiss-startup-banner"
                     title="关闭提示"
                     style="width:18px;height:18px;border:none;border-radius:4px;background:transparent;color:var(--muted);display:inline-flex;align-items:center;justify-content:center;cursor:pointer"
                   >✕</button>
                 </div>
               </div>`
            : ""
        }
        <div class="hairline-divider"></div>
        <div style="display:flex;flex-direction:column;gap:3px">
          <div class="card-header-row">
            <span class="card-title-medium">自动隐藏图标</span>
            <button
              type="button"
              class="toggle-switch ${state.autoHideWhenDisconnected ? "on" : ""}"
              data-action="toggle-auto-hide"
              aria-pressed="${state.autoHideWhenDisconnected}"
            ></button>
          </div>
          <div class="settings-sub-hint">当连接上随身 WiFi 设备时自动显示，断开后自动隐藏</div>
        </div>
      </section>

      <!-- Card 5: Software Update (Fixed Slot #5) -->
      ${renderUpdateCard(state)}

      <!-- Card 6: Device Info, Adaptation Profile & Open-Source Mirrors -->
      <section class="magpie-card" data-key="set-info">
        <div style="padding:10px 14px" class="card-header-row">
          <span style="font-size:12px;color:var(--muted);flex-shrink:0">型号 / 固件</span>
          <span class="mono text-ellipsis" style="font-size:11.5px;color:var(--muted);max-width:210px" title="${escapeHtml(modelFwText)}">${escapeHtml(modelFwText)}</span>
        </div>
        <div class="hairline-divider"></div>
        <div style="padding:8.5px 14px" class="card-header-row">
          <span style="font-size:12px;color:var(--muted)">适配状态</span>
          <div style="display:flex;align-items:center;gap:8px">
            <span style="display:inline-flex;align-items:center;gap:4.5px;font-size:11.5px;font-weight:500;color:${profileTextColor}">
              <span class="status-dot" style="background:${profileDotColor}"></span>
              ${escapeHtml(profileLabel)}
            </span>
            <button
              type="button"
              class="btn btn-canvas btn-canvas-accent btn-repo-chip"
              data-action="copy-diagnostic"
              title="复制已自动脱敏的设备字段快照，用于反馈新机型适配"
              ${!state.isOnTargetNetwork || state.isExportingDiagnostic ? "disabled" : ""}
            >${state.isExportingDiagnostic ? "读取中…" : "复制快照"}</button>
          </div>
        </div>
        <div class="hairline-divider"></div>
        <div style="padding:8.5px 14px" class="card-header-row">
          <span style="font-size:12px;color:var(--muted);flex-shrink:0">问题反馈</span>
          <div style="display:flex;align-items:center;gap:8px;min-width:0">
            <span class="text-ellipsis" style="font-size:11.5px;color:var(--muted)" title="${escapeHtml(FEEDBACK_EMAIL)}">${escapeHtml(FEEDBACK_EMAIL)}</span>
            <button
              type="button"
              class="btn btn-canvas btn-canvas-accent btn-repo-chip"
              style="flex-shrink:0"
              data-action="copy-feedback-email"
              title="复制反馈邮箱，反馈问题或新机型适配建议时可附带上方脱敏快照"
            >复制邮箱</button>
          </div>
        </div>
        <div class="hairline-divider"></div>
        <div style="padding:8.5px 14px" class="card-header-row">
          <span style="font-size:12px;color:var(--muted)">开源仓库</span>
          <div style="display:flex;gap:6px">
            <button
              type="button"
              class="btn btn-canvas btn-canvas-accent btn-repo-chip"
              data-action="open-external"
              data-url="https://cnb.cool/xxooioo/MiFiBar"
              title="访问腾讯云 CNB 国内高速镜像仓库"
            >CNB 镜像 ↗</button>
            <button
              type="button"
              class="btn btn-canvas btn-canvas-accent btn-repo-chip"
              data-action="open-external"
              data-url="https://github.com/xxooioo/MiFiBar"
              title="访问 GitHub 开源主仓库"
            >GitHub ↗</button>
          </div>
        </div>
      </section>
    </div>
  `;

  return `
    <div class="shell-root" data-key="settings-shell">
      <header class="settings-header" data-key="settings-header">
        <button type="button" class="link-btn" data-action="close-settings" style="font-size:12px">‹ 返回</button>
        <span class="settings-title">设置</span>
        <span style="width:40px"></span>
      </header>

      <div class="shell-body" data-key="shell-body">
        ${renderMagpieScroll("settings", settingsStackHtml)}
        ${renderToastOverlay(state, false)}
      </div>

      ${renderBottomStatusBar(`MiFiBar v${state.appVersion}`)}
    </div>
  `;
}
