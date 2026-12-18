import type { AppViewStateDto, MainTab } from "../types";

export function escapeHtml(raw: string): string {
  return raw
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

/**
 * 4-bar stepped signal SVG matching `MenuBarIconRenderer.swift` (`18 × 14` reference geometry).
 */
export function renderSteppedSignalSvg(
  activeBars: number,
  isOffline: boolean,
  colorCss: string,
  width = 15,
  height = 13,
): string {
  const clamped = Math.max(0, Math.min(4, Math.round(activeBars)));
  const specs: Array<[number, number, number]> = [
    [1.5, 9.5, 3.5],
    [5.6, 6.8, 6.2],
    [9.7, 4.0, 9.0],
    [13.8, 1.0, 12.0],
  ];
  const rects = specs
    .map(([x, y, h], idx) => {
      const opacity = isOffline ? 0.28 : idx < clamped ? 1.0 : 0.28;
      return `<rect x="${x}" y="${y}" width="2.7" height="${h}" rx="1" ry="1" fill="${colorCss}" fill-opacity="${opacity}" />`;
    })
    .join("");
  return `<svg width="${width}" height="${height}" viewBox="0 0 18 14" aria-hidden="true">${rects}</svg>`;
}

export function renderTopHeaderBar(
  state: AppViewStateDto,
  isManualRefreshing: boolean,
): string {
  const snap = state.snapshot;
  const isWarmBootstrapping = state.isInitialBootstrapPending && snap !== null;
  const displayAsOnline = state.isOnline || isWarmBootstrapping;

  const activeBars = displayAsOnline ? (snap ? snap.signalBars4 : 4) : 0;
  const signalColor = displayAsOnline ? "var(--accent)" : "var(--muted)";

  let pillHtml: string;
  if (!displayAsOnline || !snap) {
    const label = state.isConnecting ? "连接中…" : "未连接";
    pillHtml = `<span class="net-pill offline">${label}</span>`;
  } else {
    const isLocked = snap.isLockedAwaitingReadPassword;
    const hasSignal =
      !isLocked && snap.isConnected && snap.networkBadge !== "无服务";
    const cls = hasSignal ? "online" : "warn";
    const badgeText = isLocked ? "待解锁" : snap.networkBadge;
    pillHtml = `<span class="net-pill ${cls}"><span class="status-dot"></span>${escapeHtml(
      badgeText,
    )}</span>`;
  }

  let subtitle: string;
  if (!displayAsOnline || !snap) {
    subtitle = `网关 ${state.gatewayIP}`;
  } else if (snap.isLockedAwaitingReadPassword) {
    subtitle = `${snap.deviceDisplayName} · 网关 ${state.gatewayIP}`;
  } else {
    const activeSlot = state.cardDetails.find(
      (c) => c.rawValue === snap.activeSim,
    );
    const parts: string[] = [];
    if (snap.carrierName.trim()) {
      parts.push(snap.carrierName.trim());
    }
    if (activeSlot) {
      parts.push(activeSlot.shortTitle);
    }
    subtitle = parts.length > 0 ? parts.join(" · ") : state.gatewayIP;
  }

  const spinning = isManualRefreshing || state.isConnecting;
  const gearTitle = state.hasAvailableUpdateBadge
    ? "设置（发现新版本可更新）"
    : "设置（外观 / 强调色 / 套餐 / 连接）";

  return `
    <header class="top-header" data-key="top-header">
      <div class="header-identity">
        <div class="signal-squircle">
          ${renderSteppedSignalSvg(activeBars, !displayAsOnline, signalColor)}
        </div>
        <div class="header-titles">
          <div class="header-title-row">
            <span class="app-title">MiFiBar</span>
            ${pillHtml}
          </div>
          <div class="header-subtitle" title="${escapeHtml(subtitle)}">${escapeHtml(
            subtitle,
          )}</div>
        </div>
      </div>

      <div class="header-actions">
        <button
          type="button"
          class="icon-btn"
          data-action="refresh-now"
          title="立即刷新"
        >
          <svg
            class="refresh-svg ${spinning ? "spinning" : ""}"
            width="14"
            height="14"
            viewBox="0 0 16 16"
            fill="none"
            aria-hidden="true"
          >
            <path
              d="M 13.5 8 A 5.5 5.5 0 1 1 11.9 4.1 M 13.5 2.5 V 5.5 H 10.5"
              stroke="currentColor"
              stroke-width="1.45"
              stroke-linecap="round"
              stroke-linejoin="round"
            />
          </svg>
        </button>

        <button
          type="button"
          class="icon-btn"
          data-action="open-web-admin"
          title="打开网页后台 (${escapeHtml(state.gatewayIP)})"
        >
          <svg width="13.5" height="13.5" viewBox="0 0 16 16" fill="none" aria-hidden="true">
            <path
              d="M6.2 3.2H3.8C3.03 3.2 2.4 3.83 2.4 4.6V12.2C2.4 12.97 3.03 13.6 3.8 13.6H11.4C12.17 13.6 12.8 12.97 12.8 12.2V9.8M9.5 2.4H13.6M13.6 2.4V6.5M13.6 2.4L7.4 8.6"
              stroke="currentColor"
              stroke-width="1.45"
              stroke-linecap="round"
              stroke-linejoin="round"
            />
          </svg>
        </button>

        <button
          type="button"
          class="icon-btn"
          data-action="open-settings"
          title="${gearTitle}"
        >
          <svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true">
            <circle cx="8" cy="8" r="2.1" stroke="currentColor" stroke-width="1.4" />
            <path
              d="M13.1 9.65a1.1 1.1 0 0 0 .22 1.21l.04.04a1.33 1.33 0 1 1-1.88 1.88l-.04-.04a1.1 1.1 0 0 0-1.21-.22 1.1 1.1 0 0 0-.67 1.01v.12a1.33 1.33 0 1 1-2.66 0v-.06a1.1 1.1 0 0 0-.72-1.01 1.1 1.1 0 0 0-1.21.22l-.04.04a1.33 1.33 0 1 1-1.88-1.88l.04-.04a1.1 1.1 0 0 0 .22-1.21 1.1 1.1 0 0 0-1.01-.67h-.12a1.33 1.33 0 1 1 0-2.66h.06a1.1 1.1 0 0 0 1.01-.72 1.1 1.1 0 0 0-.22-1.21l-.04-.04a1.33 1.33 0 1 1 1.88-1.88l.04.04a1.1 1.1 0 0 0 1.21.22h.05a1.1 1.1 0 0 0 .67-1.01v-.12a1.33 1.33 0 1 1 2.66 0v.06a1.1 1.1 0 0 0 .67 1.01 1.1 1.1 0 0 0 1.21-.22l.04-.04a1.33 1.33 0 1 1 1.88 1.88l-.04.04a1.1 1.1 0 0 0-.22 1.21v.05a1.1 1.1 0 0 0 1.01.67h.12a1.33 1.33 0 1 1 0 2.66h-.06a1.1 1.1 0 0 0-1.01.67Z"
              stroke="currentColor"
              stroke-width="1.25"
              stroke-linecap="round"
              stroke-linejoin="round"
            />
          </svg>
          ${state.hasAvailableUpdateBadge ? '<span class="gear-badge-dot" data-key="gear-badge"></span>' : ""}
        </button>
      </div>
    </header>
  `;
}

export function renderSegmentedTabBar(state: AppViewStateDto): string {
  const snap = state.snapshot;
  const unreadFromSnap = snap ? snap.unreadSmsCount : 0;
  const unreadCount =
    unreadFromSnap > 0 ? unreadFromSnap : state.unreadSmsListCount;
  const isSmsFull =
    state.smsTotalCapacity > 0 && state.smsUsedCount >= state.smsTotalCapacity;

  let smsBadgeHtml = "";
  if (isSmsFull && unreadCount === 0) {
    smsBadgeHtml = '<span class="seg-badge alert">满</span>';
  } else if (unreadCount > 0) {
    const label = unreadCount > 99 ? "99+" : String(unreadCount);
    const cls = isSmsFull ? "seg-badge alert" : "seg-badge";
    smsBadgeHtml = `<span class="${cls}">${label}</span>`;
  }

  const devCountHtml =
    state.onlineDevices.length > 0
      ? `<span class="seg-count">${state.onlineDevices.length}</span>`
      : "";

  const tabs: Array<{ key: MainTab; title: string; extra: string }> = [
    { key: "overview", title: "概览", extra: "" },
    { key: "devices", title: "设备", extra: devCountHtml },
    { key: "sms", title: "短信", extra: smsBadgeHtml },
  ];
  if (state.supportsSimSwitching) {
    tabs.push({ key: "sim", title: "切卡", extra: "" });
  }

  const buttons = tabs
    .map((t) => {
      const active = state.selectedTab === t.key ? "active" : "";
      return `<button type="button" class="seg-btn ${active}" data-key="tab:${t.key}" data-action="select-tab" data-tab="${t.key}"><span>${t.title}</span>${t.extra}</button>`;
    })
    .join("");

  return `<nav class="segmented-wrap" data-key="seg-tabs"><div class="segmented-track">${buttons}</div></nav>`;
}

export function renderInlineReadAuthBanner(state: AppViewStateDto): string {
  const readAuthMsg = state.snapshot?.readAuthErrorMessage?.trim() ?? "";
  if (!readAuthMsg) {
    return "";
  }
  return `
    <div class="read-auth-inline-wrap" data-key="read-auth-inline">
      <div class="read-auth-inline-banner">
        <svg
          class="read-auth-inline-icon"
          width="13.5"
          height="13.5"
          viewBox="0 0 20 20"
          fill="none"
          aria-hidden="true"
        >
          <path
            d="M10 2.2L3.8 4.9V9.6C3.8 13.7 6.45 17.35 10 18.4C13.55 17.35 16.2 13.7 16.2 9.6V4.9L10 2.2Z"
            stroke="currentColor"
            stroke-width="1.65"
            stroke-linejoin="round"
          />
          <rect
            x="7.8"
            y="9.5"
            width="4.4"
            height="3.6"
            rx="0.9"
            stroke="currentColor"
            stroke-width="1.5"
          />
          <path
            d="M8.6 9.5V8.3C8.6 7.53 9.23 6.9 10 6.9C10.77 6.9 11.4 7.53 11.4 8.3V9.5"
            stroke="currentColor"
            stroke-width="1.5"
            stroke-linecap="round"
          />
        </svg>
        <span class="read-auth-inline-text">${escapeHtml(readAuthMsg)}</span>
        <button
          type="button"
          class="read-auth-inline-action"
          data-action="open-settings"
        >去设置 ›</button>
      </div>
    </div>
  `;
}

export function renderOfflineGateView(state: AppViewStateDto): string {
  const hintHtml = state.lastOfflineTrafficHint
    ? `<div class="gate-hint tabular">${escapeHtml(state.lastOfflineTrafficHint)}</div>`
    : "";

  return `
    <section class="gate-wrap" data-key="gate-offline">
      <div class="gate-icon-box" style="opacity:0.75">
        ${renderSteppedSignalSvg(0, true, "var(--muted)", 20, 16)}
      </div>
      <div class="gate-text-group">
        <div class="gate-title">未检测到随身 Wi-Fi</div>
        <p class="gate-desc">未能从 ${escapeHtml(state.gatewayIP)} 识别到受支持的中兴随身 Wi-Fi。离线时仍可进入设置调整外观或本地套餐。</p>
      </div>
      <div class="gate-actions">
        <button
          type="button"
          class="btn btn-primary"
          data-action="refresh-now"
          ${state.isConnecting ? "disabled" : ""}
        >${state.isConnecting ? "连接中…" : "重试连接"}</button>
        <button type="button" class="btn btn-card" data-action="open-settings" style="font-weight:400">打开设置</button>
      </div>
      ${hintHtml}
    </section>
  `;
}

export function renderReadAuthGateView(state: AppViewStateDto): string {
  const snap = state.snapshot;
  const modelTitle = snap?.deviceDisplayName || "中兴设备";
  const errBanner = snap?.readAuthErrorMessage
    ? `<div class="inline-banner error" style="width:100%;align-items:flex-start">
         <svg width="12" height="12" viewBox="0 0 16 16" fill="currentColor" style="flex-shrink:0;margin-top:2px" aria-hidden="true">
           <path d="M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Zm0 3.2a.7.7 0 0 1 .7.7v3.1a.7.7 0 0 1-1.4 0V5.4a.7.7 0 0 1 .7-.7Zm0 6.8a.8.8 0 1 1 0-1.6.8.8 0 0 1 0 1.6Z"/>
         </svg>
         <span>${escapeHtml(snap.readAuthErrorMessage)}</span>
       </div>`
    : "";

  return `
    <section class="gate-wrap" data-key="gate-auth">
      <div class="gate-icon-box" style="color:var(--orange)">
        <svg width="20" height="20" viewBox="0 0 20 20" fill="none" aria-hidden="true">
          <path
            d="M10 2.2L3.8 4.9V9.6C3.8 13.7 6.45 17.35 10 18.4C13.55 17.35 16.2 13.7 16.2 9.6V4.9L10 2.2Z"
            stroke="currentColor"
            stroke-width="1.5"
            stroke-linejoin="round"
          />
          <rect x="7.8" y="9.5" width="4.4" height="3.6" rx="0.9" stroke="currentColor" stroke-width="1.4" />
          <path d="M8.6 9.5V8.3C8.6 7.53 9.23 6.9 10 6.9C10.77 6.9 11.4 7.53 11.4 8.3V9.5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
        </svg>
      </div>
      <div class="gate-text-group">
        <div class="gate-title">需验证管理密码以读取状态</div>
        <p class="gate-desc">当前机型（${escapeHtml(modelTitle)}）需登录后方可读取蜂窝信号与流量信息。密码仅保存在本机系统凭据管理器中。</p>
      </div>
      ${errBanner}
      <div class="gate-actions">
        <button type="button" class="btn btn-primary" data-action="open-settings">前往设置填写密码</button>
        <button
          type="button"
          class="btn btn-card"
          data-action="refresh-now"
          style="font-weight:400"
          ${state.isConnecting ? "disabled" : ""}
        >${state.isConnecting ? "检测中…" : "重新检测"}</button>
      </div>
    </section>
  `;
}

export function renderToastOverlay(
  state: AppViewStateDto,
  allowOpenSettingsLink = true,
): string {
  if (!state.toastText) {
    return "";
  }
  const showOpenSettings =
    allowOpenSettingsLink && state.toastShowsOpenSettings && !state.isSettingsOpen;
  return `
    <div class="toast-layer" data-key="toast-layer">
      <div class="toast-box ${showOpenSettings ? "interactive" : ""}">
        <span class="toast-text">${escapeHtml(state.toastText)}</span>
        ${
          showOpenSettings
            ? '<button type="button" class="link-btn" data-action="open-settings">打开设置 ›</button>'
            : ""
        }
      </div>
    </div>
  `;
}

export function renderBottomStatusBar(leftText: string): string {
  return `
    <footer class="bottom-bar" data-key="bottom-bar">
      <span class="footer-status tabular">${escapeHtml(leftText)}</span>
      <button type="button" class="quit-btn" data-action="quit-app" title="退出 MiFiBar">退出</button>
    </footer>
  `;
}
