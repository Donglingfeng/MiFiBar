import "./styles/theme.css";
import {
  renderBottomStatusBar,
  renderInlineReadAuthBanner,
  renderOfflineGateView,
  renderReadAuthGateView,
  renderSegmentedTabBar,
  renderToastOverlay,
  renderTopHeaderBar,
} from "./components/chrome";
import { morphElement } from "./components/domMorph";
import {
  installGlobalInputGuards,
  isElementComposing,
  syncAsciiImeWithActiveElement,
} from "./components/inputs";
import {
  installOverlayScrollbarGuards,
  isScrollbarDragging,
  isWheelScrolling,
  syncOverlayScrollbars,
} from "./components/scrollbar";
import { SmsDraftSyncController } from "./components/smsDraftSync";
import { DeferredStateQueue } from "./components/stateQueue";
import { HostIpc } from "./ipc";
import type {
  AppAppearance,
  AppViewStateDto,
  MainTab,
  PresetAccent,
  SimCardRaw,
} from "./types";
import {
  renderDevicesView,
  type DevicesUiState,
  validateDeviceNameClient,
} from "./views/DevicesView";
import { renderOverviewView } from "./views/OverviewView";
import {
  FEEDBACK_EMAIL,
  renderSettingsView,
  type SettingsUiState,
} from "./views/SettingsView";
import {
  renderSimSwitchView,
  type SimSwitchUiState,
} from "./views/SimSwitchView";
import {
  computeSmsCounterLocal,
  normalizeSmsRecipient,
  renderSmsView,
  resolveEffectiveSmsDraft,
  type SmsUiState,
} from "./views/SmsView";

const appRoot = document.getElementById("app") as HTMLElement;

const deferredQueue = new DeferredStateQueue<AppViewStateDto>();
const smsDraftSync = new SmsDraftSyncController();
let currentState: AppViewStateDto | null = null;
let isPointerDownOnAction = false;
let isManualRefreshing = false;
let copyOtpGeneration = 0;
let prevSettingsOpen = false;
let lastThemeKey = "";
let lastRenderedHtml = "";
let gatewayIpCheckSeq = 0;
let isSendingSms = false;
let smsDraftDebounceTimer: number | null = null;

const SMS_DRAFT_DEBOUNCE_MS = 120;

const devicesUi: DevicesUiState = {
  filterMode: "online",
  editingDeviceId: null,
  renameDraft: "",
  renameError: null,
  confirmBlockId: null,
  confirmUnblockId: null,
};

const smsUi: SmsUiState = {
  isComposeOpen: false,
  isConfirmingSend: false,
  isCleanupOpen: false,
  pendingCleanupMode: null,
  confirmDeleteId: null,
  copiedSmsId: null,
  draftRecipient: "",
  draftBody: "",
  isDraftDirty: false,
};

const simUi: SimSwitchUiState = {
  pendingCardRaw: null,
};

const settingsUi: SettingsUiState = {
  isCustomColorOpen: false,
  customHexDraft: "",
  customHexInvalid: false,
  selectedQuotaSim: null,
  quotaGbDraft: "0",
  resetDayDraft: "1",
  isQuotaDraftInitializedForSim: null,
  isCalibrateOpen: false,
  calibrateGbDraft: "0.00",
  isConfirmingZeroReset: false,
  gatewayIpDraft: "192.168.0.1",
  isGatewayDraftInitialized: false,
  credDraft: "",
  isCredVisible: false,
  isTestingConnection: false,
  hasSavedCredForDraftIp: false,
  isConfirmingClearCred: false,
};

function setLiveInputValue(id: string, value: string): void {
  const el = document.getElementById(id);
  if (
    (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) &&
    el.value !== value
  ) {
    el.value = value;
  }
}

function resetSettingsDraftsForOpen(state: AppViewStateDto): void {
  settingsUi.isGatewayDraftInitialized = false;
  settingsUi.selectedQuotaSim = null;
  settingsUi.isQuotaDraftInitializedForSim = null;
  settingsUi.credDraft = "";
  settingsUi.isCredVisible = false;
  settingsUi.isConfirmingClearCred = false;
  settingsUi.isCustomColorOpen = false;
  settingsUi.customHexInvalid = false;
  settingsUi.isCalibrateOpen = false;
  settingsUi.isConfirmingZeroReset = false;
  gatewayIpCheckSeq += 1;
  setLiveInputValue("router-cred-input", "");
  if (state.connectionFeedbackText) {
    state.connectionFeedbackText = null;
    void HostIpc.clearConnectionFeedback();
  }
}

function clearSensitiveSettingsDraftsOnClose(): void {
  settingsUi.credDraft = "";
  settingsUi.isCredVisible = false;
  settingsUi.isConfirmingClearCred = false;
  settingsUi.isConfirmingZeroReset = false;
  setLiveInputValue("router-cred-input", "");
}

function openSettingsWithFreshDrafts(): void {
  deferredQueue.invalidatePendingForOptimisticClick();
  // Dispatch `setSettingsOpen(true)` BEFORE `flushSmsDraftSyncNow()` / `renderApp()`
  // (which may call `clearConnectionFeedback()`), so backend `is_settings_open` is already `true`
  // when subsequent IPCs emit state updates (prevents settings bounce-back).
  void HostIpc.setSettingsOpen(true);
  void flushSmsDraftSyncNow();
  if (currentState) {
    currentState.isSettingsOpen = true;
    renderApp();
  }
}

function flushSmsDraftSyncNow(): Promise<void> {
  if (smsDraftDebounceTimer !== null) {
    window.clearTimeout(smsDraftDebounceTimer);
    smsDraftDebounceTimer = null;
  }
  return smsDraftSync.flushNow(
    () => ({
      isDirty: smsUi.isDraftDirty,
      recipient: smsUi.draftRecipient,
      body: smsUi.draftBody,
    }),
    (rcpt, body) => HostIpc.updateSmsDraft(rcpt, body),
    (rcpt, body, counter) => {
      smsUi.isDraftDirty = false;
      if (currentState) {
        currentState.smsDraftRecipient = rcpt;
        currentState.smsDraftBody = body;
        currentState.smsCounter = counter;
      }
    },
  );
}

function scheduleSmsDraftSync(): void {
  if (smsDraftDebounceTimer !== null) {
    window.clearTimeout(smsDraftDebounceTimer);
  }
  smsDraftDebounceTimer = window.setTimeout(() => {
    smsDraftDebounceTimer = null;
    void flushSmsDraftSyncNow();
  }, SMS_DRAFT_DEBOUNCE_MS);
}

function hexToRgb(hex: string): [number, number, number] {
  const clean = hex.replace(/^#/, "");
  if (clean.length !== 6) return [79, 70, 229];
  const n = Number.parseInt(clean, 16);
  if (Number.isNaN(n)) return [79, 70, 229];
  return [(n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff];
}

/** WCAG 2.x relative luminance (`L > 0.42` -> `#111827`, else `#FFFFFF`). */
function computeOnAccentHex(r: number, g: number, b: number): string {
  const lin = (v: number) => {
    const c = v / 255;
    return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  };
  const lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
  return lum > 0.42 ? "#111827" : "#FFFFFF";
}

function applyThemeVariables(state: AppViewStateDto): void {
  const themeKey = `${state.effectiveDark ? "1" : "0"}:${state.resolvedAccentHex}`;
  if (themeKey === lastThemeKey) {
    return;
  }
  lastThemeKey = themeKey;

  const root = document.documentElement;
  const theme = state.effectiveDark ? "dark" : "light";
  root.dataset.theme = theme;
  root.style.backgroundColor = state.effectiveDark ? "#16171B" : "#F4F5F7";
  try {
    window.sessionStorage.setItem(
      "mifibar.theme.dark",
      state.effectiveDark ? "1" : "0",
    );
  } catch {
    // Ignore storage errors.
  }

  const [r, g, b] = hexToRgb(state.resolvedAccentHex);
  const softAlpha = state.effectiveDark ? 0.18 : 0.12;
  const softHoverAlpha = state.effectiveDark ? 0.26 : 0.18;
  const borderAlpha = state.effectiveDark ? 0.45 : 0.32;
  const focusAlpha = state.effectiveDark ? 0.28 : 0.18;

  root.style.setProperty("--accent", state.resolvedAccentHex);
  root.style.setProperty("--on-accent", computeOnAccentHex(r, g, b));
  root.style.setProperty("--accent-soft", `rgba(${r}, ${g}, ${b}, ${softAlpha})`);
  root.style.setProperty(
    "--accent-soft-hover",
    `rgba(${r}, ${g}, ${b}, ${softHoverAlpha})`,
  );
  root.style.setProperty(
    "--accent-border",
    `rgba(${r}, ${g}, ${b}, ${borderAlpha})`,
  );
  root.style.setProperty("--focus-ring", `rgba(${r}, ${g}, ${b}, ${focusAlpha})`);
}

function renderMainShell(state: AppViewStateDto): string {
  const snap = state.snapshot;
  const isWarmBootstrapping = state.isInitialBootstrapPending && snap !== null;
  const showOfflineGate =
    !state.isOnline &&
    state.switchingTargetSim === null &&
    !isWarmBootstrapping;

  let bodyHtml: string;
  let showTabs = false;
  let toastHtml = "";
  if (showOfflineGate) {
    bodyHtml = renderOfflineGateView(state);
  } else if (snap?.isLockedAwaitingReadPassword) {
    bodyHtml = renderReadAuthGateView(state);
    toastHtml = renderToastOverlay(state, false);
  } else {
    showTabs = true;
    toastHtml = renderToastOverlay(state, true);
    switch (state.selectedTab) {
      case "devices":
        bodyHtml = renderDevicesView(state, devicesUi);
        break;
      case "sms":
        bodyHtml = renderSmsView(state, smsUi);
        break;
      case "sim":
        bodyHtml = state.supportsSimSwitching
          ? renderSimSwitchView(state, simUi)
          : renderOverviewView(state);
        break;
      default:
        bodyHtml = renderOverviewView(state);
        break;
    }
  }

  return `
    <div class="shell-root" data-key="main-shell">
      ${renderTopHeaderBar(state, isManualRefreshing)}
      ${showTabs ? renderSegmentedTabBar(state) : ""}
      ${showTabs ? renderInlineReadAuthBanner(state) : ""}
      <main class="shell-body" data-key="shell-body">
        ${bodyHtml}
        ${toastHtml}
      </main>
      ${renderBottomStatusBar(state.footerStatusText)}
    </div>
  `;
}

function isActiveElementComposing(): boolean {
  const activeEl = document.activeElement;
  return activeEl instanceof HTMLElement && isElementComposing(activeEl);
}

function renderApp(nextState?: AppViewStateDto, incomingSeq?: number): void {
  if (nextState) {
    const seq = incomingSeq ?? deferredQueue.allocateSeq();
    // Never mutate DOM mid-Pinyin composition or between pointerdown/pointerup/scroll drag/wheel.
    if (
      isActiveElementComposing() ||
      isPointerDownOnAction ||
      isScrollbarDragging() ||
      isWheelScrolling()
    ) {
      deferredQueue.defer(seq, nextState);
      return;
    }
    currentState = nextState;
    deferredQueue.markApplied(seq);
  }

  const state = currentState;
  if (!state) return;

  // Detect Settings open/close edges (covers BOTH in-panel gear button AND tray menu "打开设置…").
  if (!prevSettingsOpen && state.isSettingsOpen) {
    resetSettingsDraftsForOpen(state);
  } else if (prevSettingsOpen && !state.isSettingsOpen) {
    clearSensitiveSettingsDraftsOnClose();
  }
  prevSettingsOpen = state.isSettingsOpen;

  // Reconcile transient UI guards with latest backend state.
  if (state.switchingTargetSim !== null) {
    simUi.pendingCardRaw = null;
  }
  if (
    state.snapshot?.activeSim &&
    simUi.pendingCardRaw === state.snapshot.activeSim
  ) {
    simUi.pendingCardRaw = null;
  }
  const activeSlot = state.cardDetails.find(
    (c) => c.rawValue === state.snapshot?.activeSim,
  );
  if (activeSlot?.isBuiltInESIM) {
    smsUi.isComposeOpen = false;
    smsUi.isConfirmingSend = false;
  }
  if (state.smsItems.length === 0) {
    smsUi.isCleanupOpen = false;
    smsUi.pendingCleanupMode = null;
  }
  if (state.deletableSmsCount === 0) {
    smsUi.pendingCleanupMode = null;
  }
  if (
    smsUi.confirmDeleteId &&
    !state.smsItems.some((it) => it.id === smsUi.confirmDeleteId)
  ) {
    smsUi.confirmDeleteId = null;
  }
  if (
    devicesUi.editingDeviceId &&
    !state.onlineDevices.some((d) => d.id === devicesUi.editingDeviceId)
  ) {
    devicesUi.editingDeviceId = null;
    devicesUi.renameError = null;
  }
  if (
    devicesUi.confirmBlockId &&
    !state.onlineDevices.some((d) => d.id === devicesUi.confirmBlockId)
  ) {
    devicesUi.confirmBlockId = null;
  }
  if (
    devicesUi.confirmUnblockId &&
    !state.blockedDevices.some((d) => d.id === devicesUi.confirmUnblockId)
  ) {
    devicesUi.confirmUnblockId = null;
  }

  applyThemeVariables(state);

  const nextHtml = state.isSettingsOpen
    ? renderSettingsView(state, settingsUi)
    : renderMainShell(state);

  if (nextHtml !== lastRenderedHtml) {
    patchAppDomPreservingScroll(appRoot, nextHtml);
    lastRenderedHtml = nextHtml;
    syncOverlayScrollbars(appRoot);
  }

  // Re-sync ASCII IME in case a focused `[data-ascii="true"]` input disappeared from the DOM.
  syncAsciiImeWithActiveElement();
}

function handleCommittedInput(
  el: HTMLInputElement | HTMLTextAreaElement,
): void {
  const field = el.dataset.field;
  if (!field) return;

  switch (field) {
    case "custom-hex":
      settingsUi.customHexDraft = el.value;
      settingsUi.customHexInvalid = false;
      renderApp();
      break;
    case "quota-gb":
      settingsUi.quotaGbDraft = el.value;
      renderApp();
      break;
    case "reset-day":
      settingsUi.resetDayDraft = el.value;
      renderApp();
      break;
    case "calibrate-gb":
      settingsUi.calibrateGbDraft = el.value;
      break;
    case "gateway-ip": {
      const typed = el.value;
      settingsUi.gatewayIpDraft = typed;
      if (settingsUi.isConfirmingClearCred) {
        settingsUi.isConfirmingClearCred = false;
        renderApp();
      }
      if (currentState?.connectionFeedbackText) {
        currentState.connectionFeedbackText = null;
        void HostIpc.clearConnectionFeedback();
        renderApp();
      }
      const seq = ++gatewayIpCheckSeq;
      const trimmed = typed.trim();
      void HostIpc.checkHasSavedPassword(trimmed).then((hasSaved) => {
        if (
          seq !== gatewayIpCheckSeq ||
          settingsUi.gatewayIpDraft.trim() !== trimmed
        ) {
          return;
        }
        if (settingsUi.hasSavedCredForDraftIp !== hasSaved) {
          settingsUi.hasSavedCredForDraftIp = hasSaved;
          renderApp();
        }
      });
      break;
    }
    case "router-cred":
      settingsUi.credDraft = el.value;
      if (currentState?.connectionFeedbackText) {
        currentState.connectionFeedbackText = null;
        void HostIpc.clearConnectionFeedback();
        renderApp();
      }
      break;
    case "device-rename":
      devicesUi.renameDraft = el.value;
      if (devicesUi.renameError) {
        devicesUi.renameError = null;
        renderApp();
      }
      break;
    case "sms-recipient":
    case "sms-body": {
      const fallbackDraft = currentState
        ? resolveEffectiveSmsDraft(currentState, smsUi)
        : { recipient: "", body: "", counter: computeSmsCounterLocal("") };
      const rcpt =
        (document.getElementById("sms-recipient-input") as HTMLInputElement | null)
          ?.value ?? fallbackDraft.recipient;
      const body =
        (document.getElementById("sms-body-textarea") as HTMLTextAreaElement | null)
          ?.value ?? fallbackDraft.body;
      smsDraftSync.noteEdit();
      smsUi.draftRecipient = rcpt;
      smsUi.draftBody = body;
      smsUi.isDraftDirty = true;

      const counter = computeSmsCounterLocal(body);
      if (currentState) {
        currentState.smsDraftRecipient = rcpt;
        currentState.smsDraftBody = body;
        currentState.smsCounter = counter;
      }

      const label = document.getElementById("sms-counter-label");
      if (label) {
        label.textContent = `${counter.codeUnits} / ${counter.currentCap} 字符 (${counter.parts} 条)`;
        label.style.color = counter.isOverLimit ? "var(--red)" : "var(--muted)";
      }
      const sendBtn = document.getElementById(
        "sms-send-btn",
      ) as HTMLButtonElement | null;
      if (sendBtn) {
        sendBtn.disabled = Boolean(currentState?.isWriteBusy) || counter.isOverLimit;
      }
      if (smsUi.isConfirmingSend) {
        smsUi.isConfirmingSend = false;
        renderApp();
      }
      scheduleSmsDraftSync();
      break;
    }
    default:
      break;
  }
}

function dispatchAction(action: string, dataset: DOMStringMap): void {
  switch (action) {
    case "refresh-now": {
      if (isManualRefreshing) return;
      isManualRefreshing = true;
      renderApp();
      const started = performance.now();
      void HostIpc.refreshNow().finally(() => {
        const elapsed = performance.now() - started;
        const rem = (680 - (elapsed % 680)) % 680;
        window.setTimeout(() => {
          isManualRefreshing = false;
          renderApp();
        }, rem);
      });
      break;
    }
    case "open-web-admin":
      void HostIpc.openWebAdmin();
      break;
    case "open-settings":
      openSettingsWithFreshDrafts();
      break;
    case "open-settings-calibrate": {
      const targetCard =
        (dataset.card as SimCardRaw | undefined) ??
        currentState?.snapshot?.activeSim ??
        currentState?.preferredQuotaSim ??
        "11";
      openSettingsWithFreshDrafts();
      settingsUi.selectedQuotaSim = targetCard;
      settingsUi.isQuotaDraftInitializedForSim = null;
      settingsUi.isCalibrateOpen = true;
      settingsUi.isConfirmingZeroReset = false;
      renderApp();
      setLiveInputValue("quota-gb-input", settingsUi.quotaGbDraft);
      setLiveInputValue("reset-day-input", settingsUi.resetDayDraft);
      setLiveInputValue("calibrate-gb-input", settingsUi.calibrateGbDraft);
      break;
    }
    case "dismiss-traffic-gap": {
      const card =
        (dataset.card as SimCardRaw | undefined) ??
        settingsUi.selectedQuotaSim ??
        currentState?.snapshot?.activeSim ??
        currentState?.preferredQuotaSim ??
        "11";
      if (currentState) {
        const activeRaw =
          currentState.snapshot?.activeSim ?? currentState.preferredQuotaSim;
        if (activeRaw === card) {
          currentState.activeTraffic.hasPossibleGap = false;
          currentState.activeTraffic.gapNoticeText = null;
        }
        const slot = currentState.cardDetails.find((c) => c.rawValue === card);
        if (slot) {
          slot.traffic.hasPossibleGap = false;
          slot.traffic.gapNoticeText = null;
        }
      }
      renderApp();
      void HostIpc.dismissTrafficGapWarning(card);
      break;
    }
    case "close-settings":
      deferredQueue.invalidatePendingForOptimisticClick();
      if (currentState) {
        currentState.isSettingsOpen = false;
        renderApp();
      }
      void HostIpc.setSettingsOpen(false);
      break;
    case "select-tab": {
      const tab = dataset.tab as MainTab | undefined;
      if (tab) {
        if (currentState?.selectedTab === "sms" && tab !== "sms") {
          void flushSmsDraftSyncNow();
        }
        deferredQueue.invalidatePendingForOptimisticClick();
        if (currentState) {
          currentState.selectedTab = tab;
          renderApp();
        }
        void HostIpc.selectTab(tab);
      }
      break;
    }
    case "quit-app":
      void HostIpc.quitApp();
      break;

    // Appearance & Accent
    case "set-appearance": {
      const mode = dataset.mode as AppAppearance | undefined;
      if (mode) void HostIpc.setAppearance(mode);
      break;
    }
    case "select-preset-accent": {
      const accent = dataset.accent as PresetAccent | undefined;
      if (accent) {
        settingsUi.isCustomColorOpen = false;
        settingsUi.customHexInvalid = false;
        renderApp();
        void HostIpc.selectPresetAccent(accent);
      }
      break;
    }
    case "toggle-custom-color":
      if (!settingsUi.isCustomColorOpen && currentState) {
        settingsUi.customHexDraft =
          currentState.customAccentHex || currentState.resolvedAccentHex;
      }
      settingsUi.isCustomColorOpen = !settingsUi.isCustomColorOpen;
      settingsUi.customHexInvalid = false;
      renderApp();
      break;
    case "pick-inline-hex": {
      const hex = dataset.hex;
      if (hex) {
        settingsUi.customHexDraft = hex;
        settingsUi.customHexInvalid = false;
        setLiveInputValue("custom-hex-input", hex);
        renderApp();
        void HostIpc.selectCustomAccent(hex);
      }
      break;
    }
    case "apply-custom-hex": {
      const cleaned = settingsUi.customHexDraft.trim().replace(/^#/, "");
      if (!/^[0-9A-Fa-f]{6}$/.test(cleaned)) {
        settingsUi.customHexInvalid = true;
        renderApp();
      } else {
        const normalized = `#${cleaned.toUpperCase()}`;
        settingsUi.customHexDraft = normalized;
        settingsUi.customHexInvalid = false;
        settingsUi.isCustomColorOpen = false;
        renderApp();
        void HostIpc.selectCustomAccent(normalized);
      }
      break;
    }

    // Local Quota & Calibration
    case "select-quota-sim": {
      const card = dataset.card as SimCardRaw | undefined;
      if (card) {
        settingsUi.selectedQuotaSim = card;
        settingsUi.isQuotaDraftInitializedForSim = null;
        settingsUi.isCalibrateOpen = false;
        renderApp();
        setLiveInputValue("quota-gb-input", settingsUi.quotaGbDraft);
        setLiveInputValue("reset-day-input", settingsUi.resetDayDraft);
      }
      break;
    }
    case "save-quota": {
      const card =
        settingsUi.selectedQuotaSim ?? currentState?.preferredQuotaSim ?? "11";
      const trimmedQ = settingsUi.quotaGbDraft.trim();
      const q = trimmedQ === "" ? 0 : Number(trimmedQ);
      const trimmedD = settingsUi.resetDayDraft.trim();
      const d = trimmedD === "" ? 1 : Number(trimmedD);
      if (!Number.isFinite(q) || q < 0 || q > 999999) {
        void HostIpc.showValidationToast(
          "请输入合法的月套餐额度（纯数字 GB，0 为不限）",
        );
        return;
      }
      if (!Number.isInteger(d) || d < 1 || d > 28) {
        void HostIpc.showValidationToast("清零日需为 1 至 28 之间的整数");
        return;
      }
      const roundedQ = Math.round(q * 10) / 10;
      const formattedQ =
        roundedQ <= 0
          ? "0"
          : Math.abs(Math.round(roundedQ) - roundedQ) < 0.001
            ? roundedQ.toFixed(0)
            : roundedQ.toFixed(1);
      settingsUi.quotaGbDraft = formattedQ;
      settingsUi.resetDayDraft = String(d);
      settingsUi.isQuotaDraftInitializedForSim = card;
      setLiveInputValue("quota-gb-input", formattedQ);
      setLiveInputValue("reset-day-input", String(d));
      renderApp();
      void HostIpc.saveLocalQuota(card, roundedQ, d);
      break;
    }
    case "toggle-calibrate": {
      settingsUi.isCalibrateOpen = !settingsUi.isCalibrateOpen;
      settingsUi.isConfirmingZeroReset = false;
      if (settingsUi.isCalibrateOpen && currentState) {
        const slot = currentState.cardDetails.find(
          (c) => c.rawValue === settingsUi.selectedQuotaSim,
        );
        if (slot) {
          settingsUi.calibrateGbDraft = slot.traffic.usedGB.toFixed(2);
        }
      }
      renderApp();
      break;
    }
    case "confirm-calibrate": {
      const card =
        settingsUi.selectedQuotaSim ?? currentState?.preferredQuotaSim ?? "11";
      const val = Number(settingsUi.calibrateGbDraft.trim());
      if (!Number.isFinite(val) || val < 0 || val > 999999) {
        void HostIpc.showValidationToast("请输入有效的已用流量数值 (GB)");
        return;
      }
      settingsUi.isCalibrateOpen = false;
      settingsUi.isConfirmingZeroReset = false;
      if (currentState) {
        const activeRaw =
          currentState.snapshot?.activeSim ?? currentState.preferredQuotaSim;
        if (activeRaw === card) {
          currentState.activeTraffic.hasPossibleGap = false;
          currentState.activeTraffic.gapNoticeText = null;
        }
        const slot = currentState.cardDetails.find((c) => c.rawValue === card);
        if (slot) {
          slot.traffic.hasPossibleGap = false;
          slot.traffic.gapNoticeText = null;
        }
      }
      renderApp();
      void HostIpc.calibrateLocalUsage(card, val);
      break;
    }
    case "zero-reset-step": {
      if (!settingsUi.isConfirmingZeroReset) {
        settingsUi.isConfirmingZeroReset = true;
        renderApp();
      } else {
        const card =
          settingsUi.selectedQuotaSim ?? currentState?.preferredQuotaSim ?? "11";
        settingsUi.isConfirmingZeroReset = false;
        settingsUi.isCalibrateOpen = false;
        settingsUi.calibrateGbDraft = "0.00";
        if (currentState) {
          const activeRaw =
            currentState.snapshot?.activeSim ?? currentState.preferredQuotaSim;
          if (activeRaw === card) {
            currentState.activeTraffic.hasPossibleGap = false;
            currentState.activeTraffic.gapNoticeText = null;
          }
          const slot = currentState.cardDetails.find((c) => c.rawValue === card);
          if (slot) {
            slot.traffic.hasPossibleGap = false;
            slot.traffic.gapNoticeText = null;
          }
        }
        renderApp();
        void HostIpc.resetLocalUsage(card);
      }
      break;
    }

    // Connection & Credentials
    case "toggle-cred-visible": {
      const credEl = document.getElementById(
        "router-cred-input",
      ) as HTMLInputElement | null;
      const hadFocus = Boolean(credEl && document.activeElement === credEl);
      let selStart: number | null = null;
      let selEnd: number | null = null;
      if (hadFocus && credEl) {
        try {
          selStart = credEl.selectionStart;
          selEnd = credEl.selectionEnd;
        } catch {
          selStart = null;
          selEnd = null;
        }
      }
      settingsUi.isCredVisible = !settingsUi.isCredVisible;
      renderApp();
      if (hadFocus && credEl && credEl.isConnected) {
        if (document.activeElement !== credEl) {
          credEl.focus({ preventScroll: true });
        }
        if (selStart !== null && selEnd !== null) {
          try {
            credEl.setSelectionRange(selStart, selEnd);
          } catch {
            // Ignore selection range errors on type flip.
          }
        }
      }
      break;
    }
    case "toggle-experimental-writes":
      if (currentState) {
        void HostIpc.setAllowUnverifiedWrites(
          !currentState.allowUnverifiedZteWrites,
        );
      }
      break;
    case "prompt-clear-cred":
      settingsUi.isConfirmingClearCred = true;
      renderApp();
      break;
    case "cancel-clear-cred":
      settingsUi.isConfirmingClearCred = false;
      renderApp();
      break;
    case "confirm-clear-cred":
      if (settingsUi.isTestingConnection || currentState?.isWriteBusy) return;
      settingsUi.isConfirmingClearCred = false;
      settingsUi.hasSavedCredForDraftIp = false;
      settingsUi.credDraft = "";
      setLiveInputValue("router-cred-input", "");
      renderApp();
      void HostIpc.clearSavedPassword(settingsUi.gatewayIpDraft.trim());
      break;
    case "save-and-test-connection": {
      if (settingsUi.isTestingConnection || currentState?.isWriteBusy) return;
      const ip = settingsUi.gatewayIpDraft;
      const ipTrimmed = ip.trim();
      const cred = settingsUi.credDraft.length > 0 ? settingsUi.credDraft : null;
      settingsUi.isTestingConnection = true;
      renderApp();
      void HostIpc.saveAndTestConnection(ip, cred)
        .then(async (ok) => {
          if (ok) {
            settingsUi.credDraft = "";
            settingsUi.isCredVisible = false;
            setLiveInputValue("router-cred-input", "");
            const hasSaved = await HostIpc.checkHasSavedPassword(ipTrimmed);
            if (settingsUi.gatewayIpDraft.trim() === ipTrimmed) {
              settingsUi.hasSavedCredForDraftIp = hasSaved;
            }
          }
        })
        .finally(() => {
          settingsUi.isTestingConnection = false;
          renderApp();
        });
      break;
    }

    // System Preferences & Updates
    case "toggle-launch-at-login":
      if (currentState) {
        void HostIpc.setLaunchAtLogin(!currentState.launchAtLogin);
      }
      break;
    case "open-startup-settings":
      void HostIpc.openStartupSettings();
      break;
    case "dismiss-startup-banner":
      void HostIpc.dismissLoginItemBanner();
      break;
    case "toggle-auto-hide":
      if (currentState) {
        void HostIpc.setAutoHide(!currentState.autoHideWhenDisconnected);
      }
      break;
    case "check-updates":
      void HostIpc.checkForUpdates();
      break;
    case "install-update":
      void HostIpc.installAvailableUpdate();
      break;
    case "cancel-update":
      void HostIpc.cancelUpdateDownload();
      break;
    case "open-release-page": {
      const url = dataset.url?.trim() || null;
      void HostIpc.openReleasePage(url);
      break;
    }
    case "toggle-auto-check-updates":
      if (currentState) {
        void HostIpc.setAutoCheckUpdates(!currentState.autoCheckUpdates);
      }
      break;
    case "toggle-prerelease-updates":
      if (currentState) {
        void HostIpc.setIncludePrereleaseUpdates(
          !currentState.includePrereleaseUpdates,
        );
      }
      break;
    case "copy-diagnostic":
      void HostIpc.copyDiagnosticSnapshot();
      break;
    case "open-external": {
      const url = dataset.url;
      if (url) void HostIpc.openExternalUrl(url);
      break;
    }
    case "copy-feedback-email":
      void HostIpc.copyText(FEEDBACK_EMAIL, "已复制反馈邮箱");
      break;

    // SIM Switch
    case "pick-sim-slot": {
      if (currentState?.isWriteBusy) {
        void HostIpc.showValidationToast("正在执行操作，请稍候");
        return;
      }
      const card = dataset.card as SimCardRaw | undefined;
      if (!card) return;
      if (currentState?.snapshot?.activeSim === card) {
        simUi.pendingCardRaw = null;
      } else {
        simUi.pendingCardRaw = card;
      }
      renderApp();
      break;
    }
    case "cancel-sim-switch":
      simUi.pendingCardRaw = null;
      renderApp();
      break;
    case "confirm-sim-switch": {
      const card = dataset.card;
      simUi.pendingCardRaw = null;
      renderApp();
      if (card) void HostIpc.switchSim(card);
      break;
    }

    // Devices
    case "set-device-filter": {
      const mode = dataset.mode as "online" | "blocked" | undefined;
      if (mode) {
        devicesUi.filterMode = mode;
        devicesUi.editingDeviceId = null;
        devicesUi.renameError = null;
        devicesUi.confirmBlockId = null;
        devicesUi.confirmUnblockId = null;
        renderApp();
      }
      break;
    }
    case "start-rename-device": {
      const id = dataset.id;
      const name = dataset.name ?? "";
      if (id) {
        devicesUi.confirmBlockId = null;
        devicesUi.renameError = null;
        devicesUi.editingDeviceId = id;
        devicesUi.renameDraft = name;
        renderApp();
        const input = document.getElementById(`rename-input-${id}`);
        if (input instanceof HTMLInputElement) {
          input.value = name;
          input.focus();
          input.select();
        }
      }
      break;
    }
    case "cancel-device-inline":
      devicesUi.editingDeviceId = null;
      devicesUi.renameError = null;
      devicesUi.confirmBlockId = null;
      devicesUi.confirmUnblockId = null;
      renderApp();
      break;
    case "submit-rename-device": {
      const id = dataset.id;
      if (!id || currentState?.isWriteBusy) return;
      const err = validateDeviceNameClient(devicesUi.renameDraft);
      if (err) {
        devicesUi.renameError = err;
        renderApp();
        return;
      }
      devicesUi.renameError = null;
      void HostIpc.renameDevice(id, devicesUi.renameDraft.trim()).then((ok) => {
        if (ok) {
          devicesUi.editingDeviceId = null;
          devicesUi.renameError = null;
          renderApp();
        }
      });
      break;
    }
    case "prompt-block-device": {
      const id = dataset.id;
      if (id) {
        devicesUi.editingDeviceId = null;
        devicesUi.renameError = null;
        devicesUi.confirmBlockId = id;
        renderApp();
      }
      break;
    }
    case "confirm-block-device": {
      const id = dataset.id;
      if (id) {
        void HostIpc.blockDevice(id).then((ok) => {
          if (ok) {
            devicesUi.confirmBlockId = null;
            renderApp();
          }
        });
      }
      break;
    }
    case "prompt-unblock-device": {
      const id = dataset.id;
      if (id) {
        devicesUi.confirmUnblockId =
          devicesUi.confirmUnblockId === id ? null : id;
        renderApp();
      }
      break;
    }
    case "confirm-unblock-device": {
      const id = dataset.id;
      if (id) {
        void HostIpc.unblockDevice(id).then((ok) => {
          if (ok) {
            devicesUi.confirmUnblockId = null;
            renderApp();
          }
        });
      }
      break;
    }

    // SMS
    case "toggle-sms-cleanup":
      if (smsUi.isComposeOpen) {
        void flushSmsDraftSyncNow();
      }
      smsUi.isComposeOpen = false;
      smsUi.isConfirmingSend = false;
      smsUi.pendingCleanupMode = null;
      smsUi.confirmDeleteId = null;
      smsUi.isCleanupOpen = !smsUi.isCleanupOpen;
      renderApp();
      break;
    case "open-sms-cleanup":
      if (smsUi.isComposeOpen) {
        void flushSmsDraftSyncNow();
      }
      smsUi.isComposeOpen = false;
      smsUi.isConfirmingSend = false;
      smsUi.pendingCleanupMode = null;
      smsUi.isCleanupOpen = true;
      renderApp();
      break;
    case "toggle-sms-compose":
      if (smsUi.isComposeOpen) {
        void flushSmsDraftSyncNow();
      }
      smsUi.isCleanupOpen = false;
      smsUi.pendingCleanupMode = null;
      smsUi.confirmDeleteId = null;
      smsUi.isConfirmingSend = false;
      smsUi.isComposeOpen = !smsUi.isComposeOpen;
      renderApp();
      break;
    case "copy-otp": {
      const id = dataset.id;
      const code = dataset.code;
      if (id && code) {
        copyOtpGeneration += 1;
        const gen = copyOtpGeneration;
        smsUi.copiedSmsId = id;
        renderApp();
        void HostIpc.copyOtp(id, code);
        window.setTimeout(() => {
          if (copyOtpGeneration === gen && smsUi.copiedSmsId === id) {
            smsUi.copiedSmsId = null;
            renderApp();
          }
        }, 1800);
      }
      break;
    }
    case "mark-sms-read": {
      const id = dataset.id;
      if (id) void HostIpc.markSmsRead(id);
      break;
    }
    case "mark-all-sms-read":
      smsUi.pendingCleanupMode = null;
      renderApp();
      void HostIpc.markAllSmsRead();
      break;
    case "prompt-sms-cleanup": {
      const mode = dataset.mode as "oldest20" | "allRead" | undefined;
      if (mode) {
        smsUi.pendingCleanupMode =
          smsUi.pendingCleanupMode === mode ? null : mode;
        renderApp();
      }
      break;
    }
    case "cancel-sms-cleanup-confirm":
      smsUi.pendingCleanupMode = null;
      renderApp();
      break;
    case "confirm-sms-cleanup": {
      const mode = dataset.mode;
      const runBatch =
        mode === "oldest20"
          ? HostIpc.deleteOldestSms(20)
          : mode === "allRead"
            ? HostIpc.deleteAllReadSms()
            : null;
      if (runBatch) {
        void runBatch.then((ok) => {
          if (ok) {
            smsUi.pendingCleanupMode = null;
            smsUi.confirmDeleteId = null;
            smsUi.isCleanupOpen = false;
            renderApp();
          }
        });
      }
      break;
    }
    case "prompt-delete-sms": {
      const id = dataset.id;
      if (id) {
        smsUi.confirmDeleteId = smsUi.confirmDeleteId === id ? null : id;
        renderApp();
      }
      break;
    }
    case "cancel-sms-delete":
      smsUi.confirmDeleteId = null;
      renderApp();
      break;
    case "confirm-delete-sms": {
      const id = dataset.id;
      if (id) {
        void HostIpc.deleteSms(id).then((ok) => {
          if (ok) {
            smsUi.confirmDeleteId = null;
            renderApp();
          }
        });
      }
      break;
    }
    case "prompt-send-sms": {
      if (!currentState) return;
      void flushSmsDraftSyncNow();
      const draft = resolveEffectiveSmsDraft(currentState, smsUi);
      const to = normalizeSmsRecipient(draft.recipient);
      const bodyTrimmed = draft.body.trim();
      if (!to || !bodyTrimmed) {
        void HostIpc.showValidationToast("请先填写收件人号码和短信内容");
        return;
      }
      if (to.length > 20 || !/^[+*#0-9]+$/.test(to)) {
        void HostIpc.showValidationToast(
          "收件人号码格式不正确（1~20 位数字或 + 号）",
        );
        return;
      }
      if (draft.counter.isOverLimit) {
        void HostIpc.showValidationToast(
          "短信长度超出上限（最多 5 条 / 335 字符）",
        );
        return;
      }
      smsUi.isConfirmingSend = true;
      renderApp();
      break;
    }
    case "cancel-send-sms":
      smsUi.isConfirmingSend = false;
      renderApp();
      break;
    case "confirm-send-sms": {
      if (!currentState || currentState.isWriteBusy || isSendingSms) return;
      const draft = resolveEffectiveSmsDraft(currentState, smsUi);
      const rcpt = normalizeSmsRecipient(draft.recipient);
      const body = draft.body;
      isSendingSms = true;
      void (async () => {
        try {
          await flushSmsDraftSyncNow();
          const ok = await HostIpc.sendSms(rcpt, body);
          if (ok) {
            smsUi.isConfirmingSend = false;
            smsUi.isComposeOpen = false;
            smsUi.draftRecipient = "";
            smsUi.draftBody = "";
            smsUi.isDraftDirty = false;
            smsDraftSync.invalidate();
            if (currentState) {
              currentState.smsDraftRecipient = "";
              currentState.smsDraftBody = "";
              currentState.smsCounter = computeSmsCounterLocal("");
            }
            renderApp();
          }
        } finally {
          isSendingSms = false;
        }
      })();
      break;
    }
    default:
      break;
  }
}

function handleEscapeKey(): boolean {
  if (!currentState) return false;
  if (currentState.isSettingsOpen) {
    if (settingsUi.isConfirmingClearCred) {
      settingsUi.isConfirmingClearCred = false;
      renderApp();
      return true;
    }
    if (settingsUi.isConfirmingZeroReset) {
      settingsUi.isConfirmingZeroReset = false;
      renderApp();
      return true;
    }
    if (settingsUi.isCustomColorOpen) {
      settingsUi.isCustomColorOpen = false;
      settingsUi.customHexInvalid = false;
      renderApp();
      return true;
    }
    if (settingsUi.isCalibrateOpen) {
      settingsUi.isCalibrateOpen = false;
      renderApp();
      return true;
    }
    dispatchAction("close-settings", {});
    return true;
  }

  if (
    devicesUi.editingDeviceId ||
    devicesUi.confirmBlockId ||
    devicesUi.confirmUnblockId
  ) {
    devicesUi.editingDeviceId = null;
    devicesUi.renameError = null;
    devicesUi.confirmBlockId = null;
    devicesUi.confirmUnblockId = null;
    renderApp();
    return true;
  }
  if (smsUi.isConfirmingSend) {
    smsUi.isConfirmingSend = false;
    renderApp();
    return true;
  }
  if (smsUi.pendingCleanupMode) {
    smsUi.pendingCleanupMode = null;
    renderApp();
    return true;
  }
  if (smsUi.confirmDeleteId) {
    smsUi.confirmDeleteId = null;
    renderApp();
    return true;
  }
  if (simUi.pendingCardRaw) {
    simUi.pendingCardRaw = null;
    renderApp();
    return true;
  }
  return false;
}

function handleActionClick(ev: MouseEvent): void {
  const target =
    ev.target instanceof Element
      ? ev.target.closest<HTMLElement>("[data-action]")
      : null;
  if (!target || (target as HTMLButtonElement).disabled) return;

  const action = target.dataset.action;
  if (!action) return;
  dispatchAction(action, target.dataset);
}

/**
 * Updates `liveRoot` via in-place keyed DOM morphing while keeping `.magpie-scroll-wrap`
 * (`.magpie-scroll` + `.magpie-scrollbar-rail`) mounted in-place whenever `data-scroll-key`
 * is unchanged — preserving Chromium compositor wheel-latch, `<input>`/`<textarea>` undo stack,
 * `<textarea>.scrollTop`, hover states, text selection, and smooth CSS transitions.
 */
function patchAppDomPreservingScroll(
  liveRoot: HTMLElement,
  nextHtml: string,
): void {
  const tpl = document.createElement("template");
  tpl.innerHTML = nextHtml;

  const liveShell = liveRoot.firstElementChild;
  const nextShell = tpl.content.firstElementChild;
  if (
    !liveShell ||
    !nextShell ||
    liveShell.getAttribute("data-key") !== nextShell.getAttribute("data-key")
  ) {
    liveRoot.replaceChildren(tpl.content);
    return;
  }

  morphElement(liveShell, nextShell);
}

async function bootstrap(): Promise<void> {
  const flushDeferredIfIdle = () => {
    if (
      isActiveElementComposing() ||
      isPointerDownOnAction ||
      isScrollbarDragging() ||
      isWheelScrolling()
    ) {
      return;
    }
    const fresh = deferredQueue.consumeIfFresh();
    if (fresh) {
      renderApp(fresh.state, fresh.seq);
    }
  };

  installGlobalInputGuards(
    appRoot,
    (el) => {
      handleCommittedInput(el);
    },
    flushDeferredIfIdle,
  );
  installOverlayScrollbarGuards(appRoot, flushDeferredIfIdle);

  appRoot.addEventListener("focusout", (ev) => {
    const t = ev.target;
    if (
      (t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement) &&
      (t.dataset.field === "sms-recipient" || t.dataset.field === "sms-body")
    ) {
      void flushSmsDraftSyncNow();
    }
  });

  const releasePressedGuard = () => {
    if (!isPointerDownOnAction) return;
    isPointerDownOnAction = false;
    window.setTimeout(flushDeferredIfIdle, 0);
  };

  appRoot.addEventListener("pointerdown", (ev) => {
    const actionBtn =
      ev.target instanceof Element
        ? ev.target.closest<HTMLElement>("[data-action]")
        : null;
    if (actionBtn) {
      isPointerDownOnAction = true;
      // Prevent clicking the password visibility toggle from stealing focus out of `#router-cred-input`.
      if (
        actionBtn.dataset.action === "toggle-cred-visible" &&
        document.activeElement?.id === "router-cred-input"
      ) {
        ev.preventDefault();
      }
    }
  });
  window.addEventListener("pointerup", releasePressedGuard);
  window.addEventListener("pointercancel", releasePressedGuard);
  window.addEventListener("blur", () => {
    void flushSmsDraftSyncNow();
    releasePressedGuard();
  });

  appRoot.addEventListener("click", handleActionClick);

  // Keyboard shortcuts: Enter submits `[data-submit-action]` inputs; Escape cancels inline states / closes Settings.
  window.addEventListener("keydown", (ev) => {
    const t = ev.target;
    if (ev.isComposing || (t instanceof HTMLElement && isElementComposing(t))) {
      return;
    }
    if (ev.key === "Escape") {
      if (handleEscapeKey()) {
        ev.preventDefault();
      }
      return;
    }
    if (ev.key !== "Enter") return;
    if (!(t instanceof HTMLInputElement)) return;
    const submitAction = t.dataset.submitAction;
    if (!submitAction) return;
    ev.preventDefault();
    dispatchAction(submitAction, t.dataset);
  });

  // Prevent browser right-click context menu on non-input UI chrome.
  window.addEventListener("contextmenu", (ev) => {
    const t = ev.target;
    if (
      t instanceof HTMLInputElement ||
      t instanceof HTMLTextAreaElement ||
      (t instanceof Element &&
        (t.closest("[style*='user-select:text']") ||
          t.closest(".sms-body-text")))
    ) {
      return;
    }
    ev.preventDefault();
  });

  await HostIpc.onStateChanged((next) => {
    const seq = deferredQueue.allocateSeq();
    renderApp(next, seq);
  });

  const initial = await HostIpc.webviewReady();
  const initialSeq = deferredQueue.allocateSeq();
  renderApp(initial, initialSeq);
}

void bootstrap();
