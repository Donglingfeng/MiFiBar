use mifibar_core::{GatewayIPValidator, GatewayRouteMonitor, LocalNetworkIdentity};
use std::collections::HashSet;
use std::net::Ipv4Addr;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

#[derive(Debug, Clone)]
pub struct PhysicalAdapterSnapshot {
    pub if_index: u32,
    pub is_usb_rndis_priority: bool,
    pub gateways: Vec<Ipv4Addr>,
    pub unicast_subnets: Vec<(u32, u32)>,
    pub unicast_ips: Vec<String>,
    pub mac_lower: Option<String>,
}

const ADAPTER_CACHE_TTL: Duration = Duration::from_secs(2);

struct AdapterCacheEntry {
    captured_at: Instant,
    snapshots: Vec<PhysicalAdapterSnapshot>,
}

fn adapter_cache() -> &'static Mutex<Option<AdapterCacheEntry>> {
    static CACHE: OnceLock<Mutex<Option<AdapterCacheEntry>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(None))
}

#[cfg(any(target_os = "windows", test))]
pub fn invalidate_adapter_cache() {
    if let Ok(mut g) = adapter_cache().lock() {
        *g = None;
    }
}

const EXCLUDED_VIRTUAL_ADAPTER_TOKENS: [&str; 16] = [
    "wintun",
    "wireguard",
    "tap-windows",
    "clash",
    "mihomo",
    "sing-box",
    "tailscale",
    "zerotier",
    "hyper-v",
    "vethernet",
    "vmware",
    "virtualbox",
    "npcap",
    "bluetooth",
    "loopback",
    "teredo",
];

pub fn is_physical_or_usb_mifi_adapter(
    if_type: u32,
    oper_status_up: bool,
    label_lower: &str,
) -> (bool, bool) {
    // Keep only UP Wi-Fi (71) and Ethernet / USB RNDIS (6) adapters.
    if !oper_status_up || (if_type != 71 && if_type != 6) {
        return (false, false);
    }
    let is_usb_rndis_priority = label_lower.contains("remote ndis")
        || label_lower.contains("rndis")
        || label_lower.contains("zte");
    if is_usb_rndis_priority {
        return (true, true);
    }
    if EXCLUDED_VIRTUAL_ADAPTER_TOKENS
        .iter()
        .any(|tok| label_lower.contains(tok))
    {
        return (false, false);
    }
    (true, false)
}

/// Uncached direct OS query (`GetAdaptersAddresses`) used by self-block guard and cache refresh.
pub fn query_active_adapters_fresh() -> Vec<PhysicalAdapterSnapshot> {
    let _ = is_physical_or_usb_mifi_adapter;
    #[cfg(target_os = "windows")]
    {
        win32_collect_adapters()
    }
    #[cfg(not(target_os = "windows"))]
    {
        Vec::new()
    }
}

/// Returns active adapters using a short-TTL cache (invalidated immediately on OS network change).
pub fn query_active_adapters() -> Vec<PhysicalAdapterSnapshot> {
    if let Ok(g) = adapter_cache().lock() {
        if let Some(entry) = g.as_ref() {
            if entry.captured_at.elapsed() < ADAPTER_CACHE_TTL {
                return entry.snapshots.clone();
            }
        }
    }
    let fresh = query_active_adapters_fresh();
    if let Ok(mut g) = adapter_cache().lock() {
        *g = Some(AdapterCacheEntry {
            captured_at: Instant::now(),
            snapshots: fresh.clone(),
        });
    }
    fresh
}

pub fn active_router_ips() -> Vec<String> {
    let mut adapters = query_active_adapters();
    adapters.sort_by_key(|a| !a.is_usb_rndis_priority);
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for adapter in &adapters {
        for gw in &adapter.gateways {
            let s = gw.to_string();
            if GatewayIPValidator::is_valid_rfc1918(&s) && seen.insert(s.clone()) {
                out.push(s);
            }
        }
    }
    out
}

pub fn is_gateway_reachable(gateway_ip: &str) -> bool {
    let trimmed = gateway_ip.trim();
    if !GatewayIPValidator::is_valid_rfc1918(trimmed) {
        return false;
    }
    let Ok(target_v4) = trimmed.parse::<Ipv4Addr>() else {
        return false;
    };
    let target_u32 = u32::from(target_v4);

    let adapters = query_active_adapters();
    for adapter in &adapters {
        if adapter.gateways.contains(&target_v4) {
            return true;
        }
    }
    for adapter in &adapters {
        for &(ip_u32, mask_u32) in &adapter.unicast_subnets {
            // Reject 169.254.0.0/16 APIPA link-local and masks shorter than /8.
            if (ip_u32 & 0xFFFF_0000) == 0xA9FE_0000 || mask_u32 < 0xFF00_0000 {
                continue;
            }
            if (ip_u32 & mask_u32) == (target_u32 & mask_u32) {
                return true;
            }
        }
    }
    false
}

fn identity_from_adapters(adapters: &[PhysicalAdapterSnapshot]) -> LocalNetworkIdentity {
    let mut ipv4_addresses = HashSet::new();
    let mut active_macs = HashSet::new();
    let mut fallback_macs = HashSet::new();

    for adapter in adapters {
        if let Some(mac) = &adapter.mac_lower {
            fallback_macs.insert(mac.clone());
        }
        if !adapter.unicast_ips.is_empty() {
            for ip in &adapter.unicast_ips {
                ipv4_addresses.insert(ip.clone());
            }
            if let Some(mac) = &adapter.mac_lower {
                active_macs.insert(mac.clone());
            }
        }
    }

    let mac_addresses_lower = if !active_macs.is_empty() {
        active_macs
    } else {
        fallback_macs
    };
    LocalNetworkIdentity::new(ipv4_addresses, mac_addresses_lower)
}

pub fn active_local_identity() -> LocalNetworkIdentity {
    let adapters = query_active_adapters();
    identity_from_adapters(&adapters)
}

/// Uncached direct OS query for active local IPs & randomized MACs before `block_device`.
pub fn fresh_local_identity() -> LocalNetworkIdentity {
    let adapters = query_active_adapters_fresh();
    identity_from_adapters(&adapters)
}

/// Zero-packet OS ARP cache lookup (`GetIpNetTable`) for `gateway_ip`.
/// Returns normalized lowercase hardware MAC (`"5c:ff:a9:73:05:15"`) to distinguish multiple physical MiFi units sharing `192.168.0.1`.
pub fn lookup_gateway_mac(gateway_ip: &str) -> Option<String> {
    let trimmed = gateway_ip.trim();
    if !GatewayIPValidator::is_valid_rfc1918(trimmed) {
        return None;
    }
    #[cfg(target_os = "windows")]
    {
        win32_lookup_gateway_mac(trimmed)
    }
    #[cfg(not(target_os = "windows"))]
    {
        None
    }
}

pub fn build_native_route_monitor() -> GatewayRouteMonitor {
    GatewayRouteMonitor::new(
        Some(Arc::new(active_router_ips)),
        Some(Arc::new(is_gateway_reachable)),
    )
    .with_local_identity_override(Arc::new(active_local_identity))
    .with_fresh_local_identity_override(Arc::new(fresh_local_identity))
    .with_gateway_mac_override(Arc::new(lookup_gateway_mac))
}

/// Starts debounced (`300ms`) OS route & IPv4 interface change notifications on Windows.
/// Enters `rt_handle` on the watcher thread so `trigger_network_change()` can spawn Tokio tasks safely.
pub fn spawn_network_change_watcher(
    route_monitor: GatewayRouteMonitor,
    rt_handle: tokio::runtime::Handle,
) {
    #[cfg(target_os = "windows")]
    {
        win32_spawn_iphelper_watcher(route_monitor, rt_handle);
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (route_monitor, rt_handle);
    }
}

#[cfg(target_os = "windows")]
fn win32_collect_adapters() -> Vec<PhysicalAdapterSnapshot> {
    use std::ptr;
    use windows_sys::Win32::Foundation::{ERROR_BUFFER_OVERFLOW, NO_ERROR};
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        GetAdaptersAddresses, GAA_FLAG_INCLUDE_GATEWAYS, GAA_FLAG_INCLUDE_PREFIX,
        IP_ADAPTER_ADDRESSES_LH,
    };
    use windows_sys::Win32::Networking::WinSock::AF_INET;

    const IF_OPER_STATUS_UP: i32 = 1;

    let flags = GAA_FLAG_INCLUDE_PREFIX | GAA_FLAG_INCLUDE_GATEWAYS;
    let mut buf_len: u32 = 32 * 1024;
    // Use `Vec<u64>` so the buffer is strictly 8-byte aligned for `IP_ADAPTER_ADDRESSES_LH`.
    let mut buffer = vec![0u64; (buf_len as usize).div_ceil(8)];
    let mut succeeded = false;

    for _ in 0..3 {
        let rc = unsafe {
            GetAdaptersAddresses(
                AF_INET as u32,
                flags,
                ptr::null(),
                buffer.as_mut_ptr() as *mut IP_ADAPTER_ADDRESSES_LH,
                &mut buf_len,
            )
        };
        if rc == NO_ERROR {
            succeeded = true;
            break;
        }
        if rc == ERROR_BUFFER_OVERFLOW {
            const MAX_ADAPTER_BUF_BYTES: u32 = 16 * 1024 * 1024;
            if buf_len == 0 || buf_len > MAX_ADAPTER_BUF_BYTES {
                return Vec::new();
            }
            buffer.resize((buf_len as usize).div_ceil(8), 0);
            continue;
        }
        return Vec::new();
    }

    if !succeeded
        || (buf_len as usize) < std::mem::size_of::<IP_ADAPTER_ADDRESSES_LH>()
        || buffer.len() * std::mem::size_of::<u64>() < std::mem::size_of::<IP_ADAPTER_ADDRESSES_LH>()
    {
        return Vec::new();
    }

    let mut snapshots = Vec::new();
    let mut cur = buffer.as_ptr() as *const IP_ADAPTER_ADDRESSES_LH;

    while !cur.is_null() {
        let adapter = unsafe { &*cur };
        let desc = unsafe { pwstr_to_string(adapter.Description) };
        let friendly = unsafe { pwstr_to_string(adapter.FriendlyName) };
        let combined_lower = format!("{desc} {friendly}").to_lowercase();
        let is_up = adapter.OperStatus == IF_OPER_STATUS_UP;

        let (keep, is_usb_rndis_priority) =
            is_physical_or_usb_mifi_adapter(adapter.IfType, is_up, &combined_lower);
        if keep {
            let mac_lower = if adapter.PhysicalAddressLength == 6
                && adapter.PhysicalAddress[..6].iter().any(|&b| b != 0)
            {
                let b = &adapter.PhysicalAddress;
                Some(format!(
                    "{:02x}:{:02x}:{:02x}:{:02x}:{:02x}:{:02x}",
                    b[0], b[1], b[2], b[3], b[4], b[5]
                ))
            } else {
                None
            };

            let mut gateways = Vec::new();
            let mut gw_ptr = adapter.FirstGatewayAddress;
            while !gw_ptr.is_null() {
                let gw = unsafe { &*gw_ptr };
                if let Some(ip) = unsafe {
                    sockaddr_to_ipv4(gw.Address.lpSockaddr, gw.Address.iSockaddrLength)
                } {
                    if !ip.is_unspecified() && !gateways.contains(&ip) {
                        gateways.push(ip);
                    }
                }
                gw_ptr = gw.Next;
            }

            let mut unicast_subnets = Vec::new();
            let mut unicast_ips = Vec::new();
            let mut uni_ptr = adapter.FirstUnicastAddress;
            while !uni_ptr.is_null() {
                let uni = unsafe { &*uni_ptr };
                if let Some(ip) = unsafe {
                    sockaddr_to_ipv4(uni.Address.lpSockaddr, uni.Address.iSockaddrLength)
                } {
                    let octets = ip.octets();
                    let is_link_local = octets[0] == 169 && octets[1] == 254;
                    if !ip.is_loopback() && !ip.is_unspecified() && !is_link_local {
                        unicast_ips.push(ip.to_string());
                        let prefix = uni.OnLinkPrefixLength.min(32);
                        if prefix >= 8 {
                            let mask = !0u32 << (32 - prefix);
                            unicast_subnets.push((u32::from(ip), mask));
                        }
                    }
                }
                uni_ptr = uni.Next;
            }

            let if_index = unsafe { adapter.Anonymous1.Anonymous.IfIndex };
            snapshots.push(PhysicalAdapterSnapshot {
                if_index,
                is_usb_rndis_priority,
                gateways,
                unicast_subnets,
                unicast_ips,
                mac_lower,
            });
        }

        cur = adapter.Next;
    }

    // Prioritize ZTE / Remote NDIS USB direct adapters ahead of generic Wi-Fi/Ethernet.
    snapshots.sort_by_key(|s| !s.is_usb_rndis_priority);
    snapshots
}

#[cfg(target_os = "windows")]
fn win32_lookup_gateway_mac(gateway_ip: &str) -> Option<String> {
    use mifibar_core::MacAddressHelper;
    use windows_sys::Win32::Foundation::{ERROR_INSUFFICIENT_BUFFER, NO_ERROR};
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        GetIpNetTable, MIB_IPNETROW_LH, MIB_IPNETTABLE,
    };

    const MIB_IPNET_TYPE_INVALID_VAL: u32 = 2;
    const MIB_IPNET_TYPE_DYNAMIC_VAL: u32 = 3;
    const MIB_IPNET_TYPE_STATIC_VAL: u32 = 4;
    const MAX_ARP_BUF_BYTES: u32 = 4 * 1024 * 1024;

    let target_v4: Ipv4Addr = gateway_ip.trim().parse().ok()?;
    let target_u32 = u32::from(target_v4);
    let adapters = query_active_adapters();
    let mut gateway_if_indices: Vec<u32> = Vec::new();
    let mut subnet_if_indices: Vec<u32> = Vec::new();
    for adapter in &adapters {
        if adapter.if_index == 0 {
            continue;
        }
        if adapter.gateways.contains(&target_v4) && !gateway_if_indices.contains(&adapter.if_index)
        {
            gateway_if_indices.push(adapter.if_index);
        }
        let on_subnet = adapter.unicast_subnets.iter().any(|&(ip_u32, mask_u32)| {
            (ip_u32 & 0xFFFF_0000) != 0xA9FE_0000
                && mask_u32 >= 0xFF00_0000
                && (ip_u32 & mask_u32) == (target_u32 & mask_u32)
        });
        if on_subnet && !subnet_if_indices.contains(&adapter.if_index) {
            subnet_if_indices.push(adapter.if_index);
        }
    }
    let preferred_if_indices = if !gateway_if_indices.is_empty() {
        gateway_if_indices
    } else {
        subnet_if_indices
    };

    let mut buf_len: u32 = 16 * 1024;
    let mut buffer = vec![0u64; (buf_len as usize).div_ceil(8)];
    let mut succeeded = false;

    for _ in 0..3 {
        let rc = unsafe {
            GetIpNetTable(
                buffer.as_mut_ptr() as *mut MIB_IPNETTABLE,
                &mut buf_len,
                0,
            )
        };
        if rc == NO_ERROR {
            succeeded = true;
            break;
        }
        if rc == ERROR_INSUFFICIENT_BUFFER {
            if buf_len == 0 || buf_len > MAX_ARP_BUF_BYTES {
                return None;
            }
            buffer.resize((buf_len as usize).div_ceil(8), 0);
            continue;
        }
        return None;
    }

    let total_bytes = (buf_len as usize).min(buffer.len() * std::mem::size_of::<u64>());
    if !succeeded || total_bytes < std::mem::size_of::<u32>() {
        return None;
    }

    let base_ptr = buffer.as_ptr() as *const u8;
    let table_ptr = buffer.as_ptr() as *const MIB_IPNETTABLE;
    let num_entries = unsafe { (*table_ptr).dwNumEntries } as usize;
    if num_entries == 0 {
        return None;
    }

    let rows_ptr = unsafe { std::ptr::addr_of!((*table_ptr).table) as *const MIB_IPNETROW_LH };
    let rows_offset = (rows_ptr as usize).saturating_sub(base_ptr as usize);
    let row_size = std::mem::size_of::<MIB_IPNETROW_LH>();
    let max_rows = total_bytes.saturating_sub(rows_offset) / row_size;
    let count = num_entries.min(max_rows);
    let rows = unsafe { std::slice::from_raw_parts(rows_ptr, count) };

    // Prioritize DYNAMIC (3) / STATIC (4) entries on the active gateway/USB-RNDIS adapter (`dwIndex`),
    // falling back to other interfaces or `OTHER (1)` only when no active dynamic/static entry exists.
    let mut best: Option<((u8, usize), String)> = None;
    for row in rows {
        let entry_type = unsafe { row.Anonymous.dwType };
        if entry_type == MIB_IPNET_TYPE_INVALID_VAL {
            continue;
        }
        if Ipv4Addr::from(u32::from_be(row.dwAddr)) != target_v4 {
            continue;
        }
        if row.dwPhysAddrLen != 6 {
            continue;
        }
        let mac_bytes = &row.bPhysAddr[..6];
        if !mac_bytes.iter().any(|&b| b != 0) || mac_bytes.iter().all(|&b| b == 0xFF) {
            continue;
        }
        let raw_mac = format!(
            "{:02x}:{:02x}:{:02x}:{:02x}:{:02x}:{:02x}",
            mac_bytes[0], mac_bytes[1], mac_bytes[2], mac_bytes[3], mac_bytes[4], mac_bytes[5]
        );
        let Some(norm) = MacAddressHelper::normalize(&raw_mac) else {
            continue;
        };
        let is_active_type =
            entry_type == MIB_IPNET_TYPE_DYNAMIC_VAL || entry_type == MIB_IPNET_TYPE_STATIC_VAL;
        let pref_pos = preferred_if_indices.iter().position(|&idx| idx == row.dwIndex);
        let rank = match (is_active_type, pref_pos) {
            (true, Some(pos)) => (0u8, pos),
            (true, None) => (1u8, usize::MAX),
            (false, Some(pos)) => (2u8, pos),
            (false, None) => (3u8, usize::MAX),
        };
        if best.as_ref().is_none_or(|(best_rank, _)| rank < *best_rank) {
            best = Some((rank, norm.wire_lower));
        }
    }
    best.map(|(_, mac)| mac)
}

#[cfg(target_os = "windows")]
unsafe fn pwstr_to_string(ptr: *const u16) -> String {
    if ptr.is_null() {
        return String::new();
    }
    let mut len = 0usize;
    while *ptr.add(len) != 0 {
        len += 1;
    }
    String::from_utf16_lossy(std::slice::from_raw_parts(ptr, len))
}

#[cfg(target_os = "windows")]
unsafe fn sockaddr_to_ipv4(
    sa: *const windows_sys::Win32::Networking::WinSock::SOCKADDR,
    sockaddr_len: i32,
) -> Option<Ipv4Addr> {
    use windows_sys::Win32::Networking::WinSock::{AF_INET, SOCKADDR_IN};
    if sa.is_null() || sockaddr_len < (std::mem::size_of::<SOCKADDR_IN>() as i32) {
        return None;
    }
    let sin = std::ptr::read_unaligned(sa as *const SOCKADDR_IN);
    if sin.sin_family != AF_INET {
        return None;
    }
    let addr_ne = sin.sin_addr.S_un.S_addr;
    Some(Ipv4Addr::from(u32::from_be(addr_ne)))
}

#[cfg(target_os = "windows")]
fn win32_spawn_iphelper_watcher(
    route_monitor: GatewayRouteMonitor,
    rt_handle: tokio::runtime::Handle,
) {
    use std::ffi::c_void;
    use std::ptr;
    use std::sync::mpsc::{self, RecvTimeoutError};
    use windows_sys::Win32::Foundation::HANDLE;
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        NotifyIpInterfaceChange, NotifyUnicastIpAddressChange, MIB_IPINTERFACE_ROW,
        MIB_NOTIFICATION_TYPE, MIB_UNICASTIPADDRESS_ROW,
    };
    use windows_sys::Win32::Networking::WinSock::AF_INET;

    let (tx, rx) = mpsc::sync_channel::<()>(1);
    let tx_box = Box::into_raw(Box::new(tx));

    unsafe extern "system" fn on_ip_interface_change(
        ctx: *const c_void,
        _row: *const MIB_IPINTERFACE_ROW,
        _kind: MIB_NOTIFICATION_TYPE,
    ) {
        if !ctx.is_null() {
            let sender = &*(ctx as *const mpsc::SyncSender<()>);
            let _ = sender.try_send(());
        }
    }

    unsafe extern "system" fn on_unicast_change(
        ctx: *const c_void,
        _row: *const MIB_UNICASTIPADDRESS_ROW,
        _kind: MIB_NOTIFICATION_TYPE,
    ) {
        if !ctx.is_null() {
            let sender = &*(ctx as *const mpsc::SyncSender<()>);
            let _ = sender.try_send(());
        }
    }

    let mut if_handle: HANDLE = ptr::null_mut();
    let mut uni_handle: HANDLE = ptr::null_mut();
    unsafe {
        let _ = NotifyIpInterfaceChange(
            AF_INET,
            Some(on_ip_interface_change),
            tx_box as *const c_void,
            false,
            &mut if_handle,
        );
        let _ = NotifyUnicastIpAddressChange(
            AF_INET,
            Some(on_unicast_change),
            tx_box as *const c_void,
            false,
            &mut uni_handle,
        );
    }

    // Keep OS notification handles alive for the lifetime of the tray process; debounce bursts by 300ms.
    let _keep_handles = (if_handle as usize, uni_handle as usize);
    std::thread::Builder::new()
        .name("mifibar-net-watch".to_string())
        .spawn(move || {
            let _handles = _keep_handles;
            let _rt_guard = rt_handle.enter();
            while rx.recv().is_ok() {
                loop {
                    match rx.recv_timeout(Duration::from_millis(300)) {
                        Ok(()) => continue,
                        Err(RecvTimeoutError::Timeout) => break,
                        Err(RecvTimeoutError::Disconnected) => return,
                    }
                }
                invalidate_adapter_cache();
                route_monitor.trigger_network_change();
            }
        })
        .ok();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adapter_filter_excludes_vpn_tunnels_and_prioritizes_zte_rndis() {
        // Clash / Mihomo / WireGuard virtual adapters are excluded
        assert_eq!(
            is_physical_or_usb_mifi_adapter(6, true, "clash tun adapter"),
            (false, false)
        );
        assert_eq!(
            is_physical_or_usb_mifi_adapter(6, true, "wireguard tunnel"),
            (false, false)
        );
        assert_eq!(
            is_physical_or_usb_mifi_adapter(131, true, "wintun"),
            (false, false)
        );
        // ZTE USB RNDIS is kept and marked high priority
        assert_eq!(
            is_physical_or_usb_mifi_adapter(
                6,
                true,
                "remote ndis based internet sharing device (zte)"
            ),
            (true, true)
        );
        // Physical Wi-Fi (71) and Parallels VirtIO Ethernet (6) are kept
        assert_eq!(
            is_physical_or_usb_mifi_adapter(71, true, "intel(r) wi-fi 6e ax211"),
            (true, false)
        );
        assert_eq!(
            is_physical_or_usb_mifi_adapter(6, true, "parallels virtio ethernet adapter"),
            (true, false)
        );
        // Down interfaces are ignored
        assert_eq!(
            is_physical_or_usb_mifi_adapter(71, false, "intel(r) wi-fi 6e ax211"),
            (false, false)
        );

        // Zero-packet live OS query must never panic
        invalidate_adapter_cache();
        let _ = active_router_ips();
        let _ = active_local_identity();
        let _ = fresh_local_identity();
        let _ = lookup_gateway_mac("192.168.0.1");
        assert!(!is_gateway_reachable("8.8.8.8"));
        assert_eq!(lookup_gateway_mac("8.8.8.8"), None);
    }
}
