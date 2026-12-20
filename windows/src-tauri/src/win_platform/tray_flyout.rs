use mifibar_core::{AppAppearance, MiFiViewModel};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use tauri::image::Image;
use tauri::tray::TrayIcon;
use tauri::{AppHandle, Manager, Rect, WebviewWindow};
#[cfg(target_os = "windows")]
use tauri::{PhysicalPosition, PhysicalSize, Position, Size};
use tokio::task::AbortHandle;

use super::webview_tune::{
    resume_webview_from_idle, set_ascii_ime_suspended, suspend_webview_for_idle,
    sync_webview_background_color,
};

#[cfg(any(target_os = "windows", test))]
pub const FLYOUT_LOGICAL_WIDTH: f64 = 380.0;
#[cfg(any(target_os = "windows", test))]
pub const FLYOUT_LOGICAL_HEIGHT: f64 = 512.0;
const BLUR_CLOSE_DEBOUNCE: Duration = Duration::from_millis(250);
const SINGLE_INSTANCE_FOCUS_IMMUNITY: Duration = Duration::from_millis(500);
const IDLE_WEBVIEW_SUSPEND_DELAY: Duration = Duration::from_secs(30);

type FlyoutLifecycleHook = Arc<dyn Fn(&AppHandle, &MiFiViewModel) + Send + Sync>;

struct FlyoutState {
    last_tray_rect: Option<Rect>,
    prefer_cursor_anchor: bool,
    closed_by_blur_at: Option<Instant>,
    focus_immunity_until: Option<Instant>,
    is_open: bool,
    is_frontend_ready: bool,
    pending_show_when_ready: bool,
    is_webview_suspended: bool,
    suspend_gen: u64,
    idle_suspend_abort: Option<AbortHandle>,
    last_applied_dark: Option<bool>,
    on_before_open: Option<Arc<dyn Fn() + Send + Sync>>,
    on_revealed: Option<FlyoutLifecycleHook>,
}

/// Coordinates tray click toggling, 250ms blur-close debounce, multi-monitor DPI positioning,
/// zero-white-flash first-frame reveal, and race-free 30-second idle WebView2 suspension.
#[derive(Clone)]
pub struct FlyoutController {
    inner: Arc<Mutex<FlyoutState>>,
}

impl Default for FlyoutController {
    fn default() -> Self {
        Self::new()
    }
}

impl FlyoutController {
    pub fn new() -> Self {
        Self {
            inner: Arc::new(Mutex::new(FlyoutState {
                last_tray_rect: None,
                prefer_cursor_anchor: false,
                closed_by_blur_at: None,
                focus_immunity_until: None,
                is_open: false,
                is_frontend_ready: false,
                pending_show_when_ready: false,
                is_webview_suspended: false,
                suspend_gen: 0,
                idle_suspend_abort: None,
                last_applied_dark: None,
                on_before_open: None,
                on_revealed: None,
            })),
        }
    }

    pub fn set_lifecycle_hooks(
        &self,
        on_before_open: Option<Arc<dyn Fn() + Send + Sync>>,
        on_revealed: Option<FlyoutLifecycleHook>,
    ) {
        let mut g = self.inner.lock().unwrap();
        g.on_before_open = on_before_open;
        g.on_revealed = on_revealed;
    }

    pub fn record_tray_rect(&self, rect: Rect) {
        self.inner.lock().unwrap().last_tray_rect = Some(rect);
    }

    pub fn mark_initial_theme_applied(&self, is_dark: bool) {
        self.inner.lock().unwrap().last_applied_dark = Some(is_dark);
    }

    pub fn sync_window_theme(&self, window: &WebviewWindow, is_dark: bool) {
        let changed = {
            let mut g = self.inner.lock().unwrap();
            if g.last_applied_dark == Some(is_dark) {
                false
            } else {
                g.last_applied_dark = Some(is_dark);
                true
            }
        };
        if changed {
            apply_dwm_flyout_style(window, is_dark);
            sync_webview_background_color(window, is_dark);
        }
    }

    pub fn mark_frontend_ready(&self, app: &AppHandle, vm: &MiFiViewModel) {
        let should_show = {
            let mut g = self.inner.lock().unwrap();
            g.is_frontend_ready = true;
            let pending = g.pending_show_when_ready;
            g.pending_show_when_ready = false;
            pending
        };
        if should_show {
            self.reveal_flyout_now(app, vm, false);
        } else {
            self.arm_idle_suspend_timer(app.clone());
        }
    }

    pub fn handle_tray_left_click_up(
        &self,
        app: &AppHandle,
        vm: &MiFiViewModel,
        click_rect: Rect,
    ) {
        self.record_tray_rect(click_rect);

        if let Some(window) = app.get_webview_window("main") {
            if window.is_visible().unwrap_or(false) {
                self.close_flyout(app, vm, false);
                return;
            }
        }

        // Prevent re-opening when clicking the tray icon just caused `Focused(false)` < 250ms ago.
        {
            let g = self.inner.lock().unwrap();
            if let Some(blurred_at) = g.closed_by_blur_at {
                if blurred_at.elapsed() < BLUR_CLOSE_DEBOUNCE {
                    return;
                }
            }
        }

        self.open_flyout(app, vm, false, false);
    }

    pub fn open_flyout(
        &self,
        app: &AppHandle,
        vm: &MiFiViewModel,
        grant_focus_immunity: bool,
        prefer_cursor_anchor: bool,
    ) {
        let (is_ready, was_suspended, before_open_hook) = {
            let mut g = self.inner.lock().unwrap();
            if let Some(ah) = g.idle_suspend_abort.take() {
                ah.abort();
            }
            g.suspend_gen = g.suspend_gen.wrapping_add(1);
            g.is_open = true;
            g.prefer_cursor_anchor = prefer_cursor_anchor;
            if grant_focus_immunity {
                g.focus_immunity_until = Some(Instant::now() + SINGLE_INSTANCE_FOCUS_IMMUNITY);
            }
            let suspended = g.is_webview_suspended;
            g.is_webview_suspended = false;
            if !g.is_frontend_ready {
                g.pending_show_when_ready = true;
            }
            (g.is_frontend_ready, suspended, g.on_before_open.clone())
        };

        if let Some(cb) = before_open_hook {
            cb();
        }

        if let Some(window) = app.get_webview_window("main") {
            if was_suspended {
                resume_webview_from_idle(&window);
            }
        }

        vm.popover_did_open();

        if is_ready {
            self.reveal_flyout_now(app, vm, true);
        } else {
            // Failsafe: reveal after 240ms even if frontend ready IPC was delayed.
            let ctrl = self.clone();
            let app_clone = app.clone();
            let vm_clone = vm.clone();
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(240)).await;
                let still_pending = {
                    let mut g = ctrl.inner.lock().unwrap();
                    let p = g.pending_show_when_ready && g.is_open;
                    if p {
                        g.pending_show_when_ready = false;
                        g.is_frontend_ready = true;
                    }
                    p
                };
                if still_pending {
                    ctrl.reveal_flyout_now(&app_clone, &vm_clone, true);
                }
            });
        }
    }

    fn reveal_flyout_now(&self, app: &AppHandle, vm: &MiFiViewModel, emit_revealed: bool) {
        let Some(window) = app.get_webview_window("main") else {
            return;
        };
        let is_dark = resolve_effective_dark(vm.appearance());
        self.sync_window_theme(&window, is_dark);

        let (anchor, prefer_cursor, revealed_hook) = {
            let g = self.inner.lock().unwrap();
            (
                g.last_tray_rect,
                g.prefer_cursor_anchor,
                g.on_revealed.clone(),
            )
        };
        position_flyout_near_tray(&window, anchor, prefer_cursor);

        let _ = window.show();
        let _ = window.set_focus();
        if emit_revealed {
            if let Some(cb) = revealed_hook {
                cb(app, vm);
            }
        }
    }

    pub fn handle_window_blur(&self, app: &AppHandle, vm: &MiFiViewModel) {
        {
            let g = self.inner.lock().unwrap();
            if !g.is_open {
                return;
            }
            if let Some(until) = g.focus_immunity_until {
                if Instant::now() < until {
                    return;
                }
            }
        }
        if !vm.is_popover_open() {
            return;
        }
        self.close_flyout(app, vm, true);
    }

    pub fn close_flyout(&self, app: &AppHandle, vm: &MiFiViewModel, from_blur: bool) {
        {
            let mut g = self.inner.lock().unwrap();
            g.is_open = false;
            g.pending_show_when_ready = false;
            if from_blur {
                g.closed_by_blur_at = Some(Instant::now());
            } else {
                g.closed_by_blur_at = None;
            }
        }

        if let Some(window) = app.get_webview_window("main") {
            set_ascii_ime_suspended(&window, false);
            let _ = window.hide();
        }

        vm.popover_did_close();
        self.arm_idle_suspend_timer(app.clone());
    }

    fn arm_idle_suspend_timer(&self, app: AppHandle) {
        let my_gen = {
            let mut g = self.inner.lock().unwrap();
            if let Some(ah) = g.idle_suspend_abort.take() {
                ah.abort();
            }
            g.suspend_gen = g.suspend_gen.wrapping_add(1);
            g.suspend_gen
        };
        let inner = self.inner.clone();
        let handle = tokio::spawn(async move {
            tokio::time::sleep(IDLE_WEBVIEW_SUSPEND_DELAY).await;
            let Some(window) = app.get_webview_window("main") else {
                return;
            };
            {
                let mut sg = inner.lock().unwrap();
                if sg.suspend_gen != my_gen || sg.is_open {
                    return;
                }
                if window.is_visible().unwrap_or(false) {
                    return;
                }
                sg.is_webview_suspended = true;
                sg.idle_suspend_abort = None;
            }
            let inner_check = inner.clone();
            let should_suspend = Arc::new(move || {
                let sg = inner_check.lock().unwrap();
                sg.suspend_gen == my_gen && sg.is_webview_suspended && !sg.is_open
            });
            suspend_webview_for_idle(&window, should_suspend);
        });
        let mut g = self.inner.lock().unwrap();
        if g.suspend_gen == my_gen && !g.is_open {
            g.idle_suspend_abort = Some(handle.abort_handle());
        } else {
            handle.abort();
        }
    }
}

// MARK: - Cached Windows Personalize Theme State (0 registry reads on poll hot path)

static CACHED_APP_DARK: AtomicU8 = AtomicU8::new(0); // 0 = uninit, 1 = light, 2 = dark
static CACHED_TASKBAR_LIGHT: AtomicU8 = AtomicU8::new(0); // 0 = uninit, 1 = dark, 2 = light

/// Refreshes cached `AppsUseLightTheme` and `SystemUsesLightTheme` values from the Windows registry.
/// Call once at startup and upon `WM_SETTINGCHANGE("ImmersiveColorSet")`.
pub fn refresh_system_theme_cache() -> (bool, bool) {
    let app_dark = query_system_app_dark_live();
    let taskbar_light = query_system_taskbar_light_live();
    CACHED_APP_DARK.store(if app_dark { 2 } else { 1 }, Ordering::Relaxed);
    CACHED_TASKBAR_LIGHT.store(if taskbar_light { 2 } else { 1 }, Ordering::Relaxed);
    (app_dark, taskbar_light)
}

/// Resolves whether the app UI should render in Dark mode based on `AppAppearance` + cached Windows Personalize registry.
pub fn resolve_effective_dark(appearance: AppAppearance) -> bool {
    match appearance {
        AppAppearance::Light => false,
        AppAppearance::Dark => true,
        AppAppearance::System => is_system_app_dark(),
    }
}

pub fn is_system_app_dark() -> bool {
    match CACHED_APP_DARK.load(Ordering::Relaxed) {
        1 => false,
        2 => true,
        _ => {
            let v = query_system_app_dark_live();
            CACHED_APP_DARK.store(if v { 2 } else { 1 }, Ordering::Relaxed);
            v
        }
    }
}

pub fn is_system_taskbar_light() -> bool {
    match CACHED_TASKBAR_LIGHT.load(Ordering::Relaxed) {
        1 => false,
        2 => true,
        _ => {
            let v = query_system_taskbar_light_live();
            CACHED_TASKBAR_LIGHT.store(if v { 2 } else { 1 }, Ordering::Relaxed);
            v
        }
    }
}

fn query_system_app_dark_live() -> bool {
    #[cfg(target_os = "windows")]
    {
        read_personalize_dword("AppsUseLightTheme").unwrap_or(1) == 0
    }
    #[cfg(not(target_os = "windows"))]
    {
        false
    }
}

fn query_system_taskbar_light_live() -> bool {
    #[cfg(target_os = "windows")]
    {
        // Win11 default has dark taskbar (`SystemUsesLightTheme == 0`).
        read_personalize_dword("SystemUsesLightTheme").unwrap_or(0) != 0
    }
    #[cfg(not(target_os = "windows"))]
    {
        false
    }
}

#[cfg(target_os = "windows")]
fn read_personalize_dword(value_name: &str) -> Option<u32> {
    read_hkcu_dword(
        r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
        value_name,
    )
}

#[cfg(target_os = "windows")]
fn query_system_text_scale_factor() -> f64 {
    normalize_windows_text_scale_percent(read_hkcu_dword(
        r"Software\Microsoft\Accessibility",
        "TextScaleFactor",
    ))
}

#[cfg(target_os = "windows")]
fn read_hkcu_dword(subkey_path: &str, value_name: &str) -> Option<u32> {
    use std::ptr;
    use windows_sys::Win32::Foundation::ERROR_SUCCESS;
    use windows_sys::Win32::System::Registry::{
        RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD,
    };

    let subkey: Vec<u16> = subkey_path.encode_utf16().chain(Some(0)).collect();
    let name_wide: Vec<u16> = value_name.encode_utf16().chain(Some(0)).collect();
    let mut val: u32 = 0;
    let mut size = std::mem::size_of::<u32>() as u32;
    let rc = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            subkey.as_ptr(),
            name_wide.as_ptr(),
            RRF_RT_REG_DWORD,
            ptr::null_mut(),
            &mut val as *mut u32 as *mut _,
            &mut size,
        )
    };
    if rc == ERROR_SUCCESS {
        Some(val)
    } else {
        None
    }
}

// MARK: - Cached Tray Icon, Tooltip & Visibility Sync

#[derive(Default)]
struct TrayVisualCache {
    last_visible: Option<bool>,
    last_icon_key: Option<(bool, i32, bool)>,
    last_tooltip_key: Option<(bool, i32)>,
    icon_rgba_cache: HashMap<(bool, i32, bool), Vec<u8>>,
}

fn tray_visual_cache() -> &'static Mutex<TrayVisualCache> {
    static CACHE: OnceLock<Mutex<TrayVisualCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(TrayVisualCache::default()))
}

/// Syncs tray icon artwork, tooltip, and auto-hide visibility with `MiFiViewModel`,
/// skipping redundant SDF redraws, GDI `HICON` rebuilds, and `Shell_NotifyIconW` IPC when unchanged.
pub fn sync_tray_visuals(tray: &TrayIcon, vm: &MiFiViewModel) {
    let (should_show, is_online, bars) = vm.tray_visual_state();
    let light_taskbar = is_system_taskbar_light();
    let effective_bars = if is_online { bars } else { 0 };
    let icon_key = (is_online, effective_bars, light_taskbar);
    let tooltip_key = (is_online, effective_bars);

    let (next_icon, next_tooltip, next_visible) = {
        let mut cache = tray_visual_cache().lock().unwrap();

        let next_icon = if cache.last_icon_key != Some(icon_key) {
            cache.last_icon_key = Some(icon_key);
            let rgba = cache
                .icon_rgba_cache
                .entry(icon_key)
                .or_insert_with(|| render_tray_signal_rgba(32, is_online, effective_bars, light_taskbar))
                .clone();
            Some(Image::new_owned(rgba, 32, 32))
        } else {
            None
        };

        let next_tooltip = if cache.last_tooltip_key != Some(tooltip_key) {
            cache.last_tooltip_key = Some(tooltip_key);
            Some(if is_online {
                format!("MiFiBar 信号 {effective_bars} 格")
            } else {
                "MiFiBar 未连接".to_string()
            })
        } else {
            None
        };

        let next_visible = if cache.last_visible != Some(should_show) {
            cache.last_visible = Some(should_show);
            Some(should_show)
        } else {
            None
        };

        (next_icon, next_tooltip, next_visible)
    };

    if let Some(icon) = next_icon {
        let _ = tray.set_icon(Some(icon));
    }
    if let Some(tooltip) = next_tooltip {
        let _ = tray.set_tooltip(Some(&tooltip));
    }
    if let Some(visible) = next_visible {
        let _ = tray.set_visible(visible);
    }
}

fn render_tray_signal_rgba(
    size_px: u32,
    is_online: bool,
    signal_bars_4: i32,
    light_taskbar: bool,
) -> Vec<u8> {
    let s = size_px.max(16) as f64;
    let clamped_bars = signal_bars_4.clamp(0, 4) as usize;
    let (fg_r, fg_g, fg_b) = if light_taskbar {
        (17u8, 24u8, 39u8) // #111827 on Light taskbar
    } else {
        (255u8, 255u8, 255u8) // #FFFFFF on Dark taskbar
    };

    // Map 18x14 reference canvas into centered square `size_px x size_px` viewport.
    let scale = s / 18.0;
    let y_offset = (s - 14.0 * scale) * 0.5;
    let bar_specs: [(f64, f64); 4] = [(1.5, 3.5), (5.6, 6.2), (9.7, 9.0), (13.8, 12.0)];
    let bar_w = 2.7 * scale;
    let bar_r = (1.0 * scale).min(bar_w * 0.5);
    let bottom_y = y_offset + 13.0 * scale;

    let mut rects = [(0.0, 0.0, 0.0, 0.0, 0.0, 0.0); 4];
    for (idx, &(rx, rh)) in bar_specs.iter().enumerate() {
        let h = rh * scale;
        let cx = (rx + 1.35) * scale;
        let cy = bottom_y - h * 0.5;
        let alpha = if !is_online {
            0.22
        } else if idx < clamped_bars {
            1.0
        } else {
            0.28
        };
        rects[idx] = (cx, cy, bar_w * 0.5, h * 0.5, bar_r.min(h * 0.5), alpha);
    }

    let aa = 0.65;
    let mut rgba = vec![0u8; (size_px * size_px * 4) as usize];
    for y in 0..size_px {
        let py = (y as f64) + 0.5;
        for x in 0..size_px {
            let px = (x as f64) + 0.5;
            let mut best_alpha = 0.0f64;
            for &(cx, cy, hw, hh, rad, bar_alpha) in &rects {
                let dx = (px - cx).abs() - (hw - rad);
                let dy = (py - cy).abs() - (hh - rad);
                let outside = dx.max(0.0).hypot(dy.max(0.0));
                let inside = dx.max(dy).min(0.0);
                let dist = outside + inside - rad;
                let cov = (0.5 - dist / (2.0 * aa)).clamp(0.0, 1.0);
                let a = cov * bar_alpha;
                if a > best_alpha {
                    best_alpha = a;
                }
            }
            if best_alpha > 0.0 {
                let off = ((y * size_px + x) * 4) as usize;
                rgba[off] = fg_r;
                rgba[off + 1] = fg_g;
                rgba[off + 2] = fg_b;
                rgba[off + 3] = (best_alpha * 255.0).round().clamp(0.0, 255.0) as u8;
            }
        }
    }
    rgba
}

/// Renders the 4-bar stepped signal icon (`MenuBarIconRenderer.swift` `18 × 14` reference geometry)
/// into an anti-aliased RGBA buffer for crisp Windows notification-area rendering.
pub fn render_tray_signal_icon(
    size_px: u32,
    is_online: bool,
    signal_bars_4: i32,
    light_taskbar: bool,
) -> Image<'static> {
    let rgba = render_tray_signal_rgba(size_px, is_online, signal_bars_4, light_taskbar);
    Image::new_owned(rgba, size_px, size_px)
}

/// Applies Win11 DWM hardware rounded corners (`DWMWCP_ROUND`) and immersive dark border.
pub fn apply_dwm_flyout_style(window: &WebviewWindow, is_dark: bool) {
    #[cfg(target_os = "windows")]
    {
        use windows_sys::Win32::Graphics::Dwm::{
            DwmSetWindowAttribute, DWMWA_USE_IMMERSIVE_DARK_MODE,
            DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND,
        };

        if let Ok(hwnd) = window.hwnd() {
            let corner_pref: i32 = DWMWCP_ROUND;
            let dark_flag: i32 = if is_dark { 1 } else { 0 };
            unsafe {
                let _ = DwmSetWindowAttribute(
                    hwnd.0,
                    DWMWA_WINDOW_CORNER_PREFERENCE as u32,
                    &corner_pref as *const i32 as *const _,
                    std::mem::size_of::<i32>() as u32,
                );
                let _ = DwmSetWindowAttribute(
                    hwnd.0,
                    DWMWA_USE_IMMERSIVE_DARK_MODE as u32,
                    &dark_flag as *const i32 as *const _,
                    std::mem::size_of::<i32>() as u32,
                );
            }
        }
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (window, is_dark);
    }
}

/// Positions the `380 × 512` (DIP) flyout adjacent to the Windows taskbar tray icon,
/// scaling by both monitor DPI and Windows Accessibility `TextScaleFactor` (matching
/// Chromium/WebView2's combined scale factor), clamping strictly inside the target monitor's
/// `rcWork`, and locking physical position & size across mixed-DPI monitors (`WM_DPICHANGED`-safe).
pub fn position_flyout_near_tray(
    window: &WebviewWindow,
    anchor_rect: Option<Rect>,
    prefer_cursor_anchor: bool,
) {
    #[cfg(target_os = "windows")]
    {
        win32_position_flyout(window, anchor_rect, prefer_cursor_anchor);
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (window, anchor_rect, prefer_cursor_anchor);
    }
}

#[cfg(target_os = "windows")]
fn win32_position_flyout(
    window: &WebviewWindow,
    anchor_rect: Option<Rect>,
    prefer_cursor_anchor: bool,
) {
    use windows_sys::Win32::Foundation::{POINT, RECT};
    use windows_sys::Win32::Graphics::Gdi::{
        GetMonitorInfoW, MonitorFromPoint, MONITORINFO, MONITOR_DEFAULTTONEAREST,
    };
    use windows_sys::Win32::UI::HiDpi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI};
    use windows_sys::Win32::UI::Shell::{
        SHAppBarMessage, ABE_LEFT, ABE_RIGHT, ABE_TOP, ABM_GETTASKBARPOS, APPBARDATA,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowExW, FindWindowW, GetCursorPos, GetWindowRect,
    };

    let win_scale = window.scale_factor().unwrap_or(1.0);
    let (ax_left, ax_top, ax_right, ax_bottom) = if prefer_cursor_anchor {
        // Right-click tray menu on any monitor (including secondary monitors) uses live cursor point.
        let mut pt = POINT { x: 0, y: 0 };
        if unsafe { GetCursorPos(&mut pt) } != 0 {
            (pt.x, pt.y, pt.x + 1, pt.y + 1)
        } else if let Some(rect) = anchor_rect {
            rect_to_physical_bounds(rect, win_scale)
        } else {
            (0, 0, 1, 1)
        }
    } else if let Some(rect) = anchor_rect {
        rect_to_physical_bounds(rect, win_scale)
    } else if let Some(r) = unsafe {
        let shell_cls: Vec<u16> = "Shell_TrayWnd\0".encode_utf16().collect();
        let notify_cls: Vec<u16> = "TrayNotifyWnd\0".encode_utf16().collect();
        let h_shell = FindWindowW(shell_cls.as_ptr(), std::ptr::null());
        if !h_shell.is_null() {
            let h_notify = FindWindowExW(
                h_shell,
                std::ptr::null_mut(),
                notify_cls.as_ptr(),
                std::ptr::null(),
            );
            let target_hwnd = if !h_notify.is_null() { h_notify } else { h_shell };
            let mut rc = RECT {
                left: 0,
                top: 0,
                right: 0,
                bottom: 0,
            };
            if GetWindowRect(target_hwnd, &mut rc) != 0 && rc.right > rc.left {
                Some((rc.left, rc.top, rc.right, rc.bottom))
            } else {
                None
            }
        } else {
            None
        }
    } {
        r
    } else {
        let mut pt = POINT { x: 0, y: 0 };
        unsafe {
            let _ = GetCursorPos(&mut pt);
        }
        (pt.x, pt.y, pt.x + 1, pt.y + 1)
    };

    let center_pt = POINT {
        x: (ax_left + ax_right) / 2,
        y: (ax_top + ax_bottom) / 2,
    };

    let hmon = unsafe { MonitorFromPoint(center_pt, MONITOR_DEFAULTTONEAREST) };
    let mut mi = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        rcMonitor: RECT {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1080,
        },
        rcWork: RECT {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        },
        dwFlags: 0,
    };
    if !hmon.is_null() {
        unsafe {
            let _ = GetMonitorInfoW(hmon, &mut mi);
        }
    }

    let mut dpi_x: u32 = 96;
    let mut dpi_y: u32 = 96;
    if !hmon.is_null() {
        let _ = unsafe { GetDpiForMonitor(hmon, MDT_EFFECTIVE_DPI, &mut dpi_x, &mut dpi_y) };
    }
    let scale = (dpi_x.max(96) as f64) / 96.0;
    let gap = (8.0 * scale).round() as i32;
    let margin = (8.0 * scale).round() as i32;

    let mut work = mi.rcWork;
    let mon = mi.rcMonitor;

    // Detect taskbar edge (including auto-hide taskbar when rcWork == rcMonitor).
    let mut abd: APPBARDATA = unsafe { core::mem::zeroed() };
    abd.cbSize = std::mem::size_of::<APPBARDATA>() as u32;
    let has_tb = unsafe { SHAppBarMessage(ABM_GETTASKBARPOS, &mut abd) } != 0;

    if work.left == mon.left
        && work.top == mon.top
        && work.right == mon.right
        && work.bottom == mon.bottom
        && has_tb
    {
        let reserve = (4.0 * scale).round() as i32;
        match abd.uEdge {
            ABE_TOP => work.top += reserve,
            ABE_LEFT => work.left += reserve,
            ABE_RIGHT => work.right -= reserve,
            _ => work.bottom -= reserve,
        }
    }

    let text_scale = query_system_text_scale_factor();
    let (flyout_w, flyout_h) = compute_flyout_physical_size(
        scale,
        text_scale,
        work.right.saturating_sub(work.left),
        work.bottom.saturating_sub(work.top),
        margin,
    );

    let (raw_x, raw_y) = if has_tb && abd.uEdge == ABE_TOP {
        let top_edge = if prefer_cursor_anchor {
            work.top
        } else {
            work.top.max(ax_bottom)
        };
        (center_pt.x - flyout_w / 2, top_edge + gap)
    } else if has_tb && abd.uEdge == ABE_LEFT {
        let left_edge = if prefer_cursor_anchor {
            work.left
        } else {
            work.left.max(ax_right)
        };
        (left_edge + gap, center_pt.y - flyout_h / 2)
    } else if has_tb && abd.uEdge == ABE_RIGHT {
        let right_edge = if prefer_cursor_anchor {
            work.right
        } else {
            work.right.min(ax_left)
        };
        (right_edge - flyout_w - gap, center_pt.y - flyout_h / 2)
    } else {
        // Standard bottom taskbar (Win10/Win11 default).
        // For right-click menu clicks (`prefer_cursor_anchor`), anchor to `work.bottom` directly
        // so elevated menu-item cursor Y does not lift the flyout away from the taskbar.
        let bottom_limit = if !prefer_cursor_anchor && ax_top > work.top + flyout_h / 2 {
            work.bottom.min(ax_top)
        } else {
            work.bottom
        };
        (center_pt.x - flyout_w / 2, bottom_limit - flyout_h - gap)
    };

    let min_x = work.left + margin;
    let max_x = (work.right - flyout_w - margin).max(min_x);
    let min_y = work.top + margin;
    let max_y = (work.bottom - flyout_h - margin).max(min_y);

    let clamped_x = raw_x.clamp(min_x, max_x);
    let clamped_y = raw_y.clamp(min_y, max_y);

    // Move onto target monitor FIRST, lock physical client size via Tauri `set_size`
    // (which preserves Win11 non-client frame insets via `AdjustWindowRectExForDpi`),
    // then re-lock position with `set_position` (`SWP_NOSIZE`) so any cross-DPI
    // `WM_DPICHANGED` adjustment cannot shift the final coordinates or shrink the client area.
    let _ = window.set_position(Position::Physical(PhysicalPosition::new(
        clamped_x, clamped_y,
    )));
    let _ = window.set_size(Size::Physical(PhysicalSize::new(
        flyout_w as u32,
        flyout_h as u32,
    )));
    let _ = window.set_position(Position::Physical(PhysicalPosition::new(
        clamped_x, clamped_y,
    )));
}

#[cfg(target_os = "windows")]
fn rect_to_physical_bounds(rect: Rect, win_scale: f64) -> (i32, i32, i32, i32) {
    let (px, py) = match rect.position {
        Position::Physical(p) => (p.x, p.y),
        Position::Logical(l) => (
            (l.x * win_scale).round() as i32,
            (l.y * win_scale).round() as i32,
        ),
    };
    let (pw, ph) = match rect.size {
        Size::Physical(s) => (s.width as i32, s.height as i32),
        Size::Logical(l) => (
            (l.width * win_scale).round() as i32,
            (l.height * win_scale).round() as i32,
        ),
    };
    (px, py, px + pw.max(1), py + ph.max(1))
}

/// Normalizes Windows `HKCU\Software\Microsoft\Accessibility\TextScaleFactor`
/// (`100..=225` percent; missing or `< 100` defaults to `1.0`, `> 225` caps at `2.25`).
#[cfg(any(target_os = "windows", test))]
fn normalize_windows_text_scale_percent(raw_percent: Option<u32>) -> f64 {
    match raw_percent {
        Some(pct) if pct >= 100 => f64::from(pct.min(225)) / 100.0,
        _ => 1.0,
    }
}

/// Computes the physical flyout client size matching Chromium/WebView2's combined
/// `dpi_scale * text_scale` (`ui/display/win/screen_win.cc`), clamped strictly inside
/// the target monitor's usable work area (`work_width - 2*margin`, `work_height - 2*margin`).
#[cfg(any(target_os = "windows", test))]
fn compute_flyout_physical_size(
    dpi_scale: f64,
    text_scale: f64,
    work_width: i32,
    work_height: i32,
    margin: i32,
) -> (i32, i32) {
    let effective_dpi = if dpi_scale.is_finite() {
        dpi_scale.max(1.0)
    } else {
        1.0
    };
    let effective_text = if text_scale.is_finite() {
        text_scale.clamp(1.0, 2.25)
    } else {
        1.0
    };
    let effective_scale = effective_dpi * effective_text;
    let desired_w = (FLYOUT_LOGICAL_WIDTH * effective_scale).round() as i32;
    let desired_h = (FLYOUT_LOGICAL_HEIGHT * effective_scale).round() as i32;
    let max_w = work_width.saturating_sub(margin.saturating_mul(2)).max(1);
    let max_h = work_height.saturating_sub(margin.saturating_mul(2)).max(1);
    (desired_w.min(max_w), desired_h.min(max_h))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_text_scale_percent_normalizes_and_clamps() {
        assert!((normalize_windows_text_scale_percent(None) - 1.0).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(0)) - 1.0).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(90)) - 1.0).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(100)) - 1.0).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(125)) - 1.25).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(150)) - 1.5).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(225)) - 2.25).abs() < 1e-9);
        assert!((normalize_windows_text_scale_percent(Some(300)) - 2.25).abs() < 1e-9);
    }

    #[test]
    fn flyout_physical_size_accounts_for_text_scale_and_clamps_to_work_area() {
        assert_eq!(
            compute_flyout_physical_size(1.0, 1.0, 1920, 1040, 8),
            (380, 512)
        );
        assert_eq!(
            compute_flyout_physical_size(1.25, 1.0, 1920, 1020, 10),
            (475, 640)
        );
        assert_eq!(
            compute_flyout_physical_size(1.0, 1.25, 1920, 1040, 8),
            (475, 640)
        );
        assert_eq!(
            compute_flyout_physical_size(1.25, 1.25, 1920, 1020, 10),
            (594, 800)
        );
        assert_eq!(
            compute_flyout_physical_size(1.5, 2.0, 1920, 1008, 12),
            (1140, 984)
        );
        assert_eq!(
            compute_flyout_physical_size(f64::NAN, f64::INFINITY, 1920, 1040, 8),
            (380, 512)
        );
    }
}
