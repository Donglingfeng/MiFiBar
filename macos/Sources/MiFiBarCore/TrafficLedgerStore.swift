import Foundation

/// Local anti-reset per-SIM traffic ledger (`1 GB = 1024^3` bytes).
/// Persists strictly in local storage and never writes to the router's Web UI traffic settings.
///
/// Tracks three orthogonal counters per deduplicated SIM record using civil-calendar integer keys
/// (immune to timezone travel and NTP clock-skew deadlocks):
/// 1. `usedBytes` (`storedCycleKey` `YYYYMMDD`): per-SIM billing cycle (`resetDay` `1...28`) for `本卡流量`.
/// 2. `monthlyUsedBytes` (`storedMonthKey` `YYYYMM`): natural calendar month (`1st 00:00`) for `本月合计`.
/// 3. `dailyUsedBytes` (`storedDayKey` `YYYYMMDD`): natural calendar day (`00:00`) for `今日合计`.
public final class TrafficLedgerStore {
    public struct CardRecord: Codable, Equatable, Sendable {
        public var cardKey: String
        public var simOptionRaw: String
        public var usedBytes: UInt64
        public var storedCycleKey: Int?
        public var monthlyUsedBytes: UInt64?
        public var storedMonthKey: Int?
        public var dailyUsedBytes: UInt64?
        public var storedDayKey: Int?
        public var storedDayStart: Date?
        public var lastRawBytes: UInt64
        public var lastRawTime: UInt64?
        public var lastSampleAt: Date?
        public var firstDropSampleAt: Date?
        public var quotaGB: Double
        public var resetDay: Int
        public var storedCycleStart: Date
        public var pendingDropCount: Int
        public var pendingDropBytes: UInt64?
        public var pendingDropTime: UInt64?
        public var needsReanchor: Bool
        public var hasPendingQuotaEdit: Bool?
        public var hasPendingUsageEdit: Bool?
        public var gapCycleKey: Int?
        public var lastGapAt: Date?
        public var lastDeviceScope: String?

        public init(
            cardKey: String,
            simOptionRaw: String,
            usedBytes: UInt64 = 0,
            storedCycleKey: Int? = nil,
            monthlyUsedBytes: UInt64? = nil,
            storedMonthKey: Int? = nil,
            dailyUsedBytes: UInt64? = nil,
            storedDayKey: Int? = nil,
            storedDayStart: Date? = nil,
            lastRawBytes: UInt64 = 0,
            lastRawTime: UInt64? = nil,
            lastSampleAt: Date? = nil,
            firstDropSampleAt: Date? = nil,
            quotaGB: Double = 0,
            resetDay: Int = 1,
            storedCycleStart: Date,
            pendingDropCount: Int = 0,
            pendingDropBytes: UInt64? = nil,
            pendingDropTime: UInt64? = nil,
            needsReanchor: Bool = false,
            hasPendingQuotaEdit: Bool? = nil,
            hasPendingUsageEdit: Bool? = nil,
            gapCycleKey: Int? = nil,
            lastGapAt: Date? = nil,
            lastDeviceScope: String? = nil
        ) {
            self.cardKey = cardKey
            self.simOptionRaw = simOptionRaw
            self.usedBytes = usedBytes
            self.storedCycleKey = storedCycleKey
            self.monthlyUsedBytes = monthlyUsedBytes
            self.storedMonthKey = storedMonthKey
            self.dailyUsedBytes = dailyUsedBytes
            self.storedDayKey = storedDayKey
            self.storedDayStart = storedDayStart
            self.lastRawBytes = lastRawBytes
            self.lastRawTime = lastRawTime
            self.lastSampleAt = lastSampleAt
            self.firstDropSampleAt = firstDropSampleAt
            self.quotaGB = TrafficLedgerStore.sanitizeGB(quotaGB)
            self.resetDay = min(28, max(1, resetDay))
            self.storedCycleStart = storedCycleStart
            self.pendingDropCount = pendingDropCount
            self.pendingDropBytes = pendingDropBytes
            self.pendingDropTime = pendingDropTime
            self.needsReanchor = needsReanchor
            self.hasPendingQuotaEdit = hasPendingQuotaEdit
            self.hasPendingUsageEdit = hasPendingUsageEdit
            self.gapCycleKey = gapCycleKey
            self.lastGapAt = lastGapAt
            self.lastDeviceScope = lastDeviceScope
        }
    }

    public static let maxSupportedGB: Double = 1_048_576.0 // 1 PiB
    private static let maxFreshResetUptimeSeconds: UInt64 = 600 // 10 minutes
    private static let maxZeroStartBytesPerSecond: UInt64 = 134_217_728 // 128 MiB/s (~1.07 Gbps)
    private static let zeroStartBurstAllowanceBytes: UInt64 = 67_108_864 // 64 MiB
    /// Maximum gap before a `00:00` boundary (`23:59:55 -> 00:00:02` or active 2.5s polling) treated as continuous live rollover.
    private static let liveBoundaryToleranceSeconds: TimeInterval = 30.0

    private static func saturatingAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? UInt64.max : sum
    }

    private static func saturatingMultiply(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (prod, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? UInt64.max : prod
    }

    /// Returns `true` only when a confirmed counter drop provably restarted from `0` in a fresh boot/reset window,
    /// preventing partial NVRAM checkpoint rollbacks (e.g. `100 GiB -> 95 GiB -> 96 GiB`) from doubling `usedBytes`.
    private static func isConfirmedZeroStartReset(
        previousRawBytes: UInt64,
        previousRawTime: UInt64?,
        previousSampleAt: Date?,
        firstDropBytes: UInt64,
        firstDropTime: UInt64?,
        confirmedBytes: UInt64,
        confirmedTime: UInt64?,
        now: Date
    ) -> Bool {
        guard let prevTime = previousRawTime,
              let dropTime = firstDropTime,
              let curTime = confirmedTime,
              curTime >= dropTime,
              confirmedBytes >= firstDropBytes else {
            return false
        }

        if let prevAt = previousSampleAt {
            let wallElapsed = now.timeIntervalSince(prevAt)
            if wallElapsed > 0 {
                if Double(curTime) > wallElapsed + 15.0 {
                    return false
                }
            } else if curTime >= prevTime {
                return false
            }
        } else if curTime >= prevTime {
            return false
        }

        guard dropTime <= maxFreshResetUptimeSeconds,
              saturatingMultiply(dropTime, 2) <= prevTime else {
            return false
        }

        let maxPlausibleFromZero = saturatingAdd(
            saturatingMultiply(dropTime, maxZeroStartBytesPerSecond),
            zeroStartBurstAllowanceBytes
        )
        guard firstDropBytes <= maxPlausibleFromZero else {
            return false
        }
        if firstDropBytes >= 1_073_741_824 && saturatingMultiply(firstDropBytes, 2) > previousRawBytes {
            return false
        }

        return true
    }

    private static func sanitizeGB(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(maxSupportedGB, max(0, value))
    }

    private struct PersistedState: Codable {
        var lastObservedCardKey: String?
        var lastActiveSimRaw: String?
        var slotToCardKey: [String: String]
        var records: [String: CardRecord]
        var deviceSlotToCardKey: [String: [String: String]]?
        var deviceLastActiveSimRaw: [String: String]?
        var deviceLastObservedCardKey: [String: String]?
        var legacyOwnerDeviceScope: String?
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private var calendar: Calendar
    private var state: PersistedState
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    /// Active hardware MiFi device scope (`nil` in unscoped legacy mode; `"mac:<hash>"` / `"model:<name>@<ip>"` in multi-device mode).
    /// Isolates per-device slot bindings, built-in eSIM records, and daily/monthly device totals while allowing physical SIMs
    /// (`iccid:<hash>`) moved across routers to automatically inherit their quota and billing-cycle usage.
    public private(set) var activeDeviceScope: String?

    // Dirty-write coalescing for pure-idle (`delta == 0`) polls & O(1) read summary cache
    private static let idlePersistIntervalSeconds: TimeInterval = 60.0
    private var hasPendingDiskFlush: Bool = false
    private var lastPersistedAt: Date?
    public private(set) var stateRevision: UInt64 = 0

    private struct CivilDayCache {
        var tzIdentifier: String
        var tzOffsetSeconds: Int
        var dayStart: Date
        var nextDayStart: Date
        var dayKey: Int
        var monthKey: Int
    }

    private struct ResolvedReadCache {
        var revision: UInt64
        var dayKey: Int
        var tzIdentifier: String
        var tzOffsetSeconds: Int
        var resolvedByCardKey: [String: ResolvedCounters]
    }

    private var civilDayCache: CivilDayCache?
    private var resolvedReadCache: ResolvedReadCache?

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.mifibar.trafficLedger.v1",
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.calendar = calendar
        if let data = defaults.data(forKey: storageKey),
           let loaded = try? self.jsonDecoder.decode(PersistedState.self, from: data) {
            self.state = loaded
            if self.reconcileCrossDevicePhysicalSlotBindings() {
                self.markStateMutated()
                self.persist()
            }
        } else {
            self.state = PersistedState(
                lastObservedCardKey: nil,
                lastActiveSimRaw: nil,
                slotToCardKey: [:],
                records: [:],
                deviceSlotToCardKey: nil,
                deviceLastActiveSimRaw: nil,
                deviceLastObservedCardKey: nil,
                legacyOwnerDeviceScope: nil
            )
        }
    }

    private func hasOnlyPureOfflinePreconfigState() -> Bool {
        guard state.slotToCardKey.isEmpty,
              state.lastActiveSimRaw == nil,
              state.lastObservedCardKey == nil,
              (state.deviceSlotToCardKey ?? [:]).isEmpty,
              (state.deviceLastActiveSimRaw ?? [:]).isEmpty,
              (state.deviceLastObservedCardKey ?? [:]).isEmpty,
              !state.records.isEmpty else {
            return false
        }
        for (key, rec) in state.records {
            guard key.hasPrefix("slot:"),
                  rec.lastSampleAt == nil,
                  rec.lastDeviceScope == nil,
                  (rec.hasPendingQuotaEdit == true || rec.hasPendingUsageEdit == true) else {
                return false
            }
        }
        return true
    }

    private func hasPersistedState(forDeviceScope scope: String) -> Bool {
        if state.legacyOwnerDeviceScope == scope {
            return true
        }
        if let slots = state.deviceSlotToCardKey?[scope], !slots.isEmpty {
            return true
        }
        if state.deviceLastActiveSimRaw?[scope] != nil {
            return true
        }
        if state.deviceLastObservedCardKey?[scope] != nil {
            return true
        }
        let devPrefix = "dev:\(scope):"
        for (key, rec) in state.records {
            if key.hasPrefix(devPrefix) || rec.lastDeviceScope == scope {
                return true
            }
        }
        return false
    }

    /// One-time smooth upgrade from a temporary `model:<MODEL>@<IP>` scope (created when ARP was temporarily unavailable)
    /// to a newly discovered hardware `mac:<hash>` scope, without losing eSIM records or swallowing live deltas.
    @discardableResult
    public func migrateDeviceScopeIfNeeded(from oldScope: String, to newScope: String) -> Bool {
        let fromTrimmed = oldScope.trimmingCharacters(in: .whitespacesAndNewlines)
        let toTrimmed = newScope.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fromTrimmed.isEmpty, !toTrimmed.isEmpty, fromTrimmed != toTrimmed else {
            return false
        }
        guard hasPersistedState(forDeviceScope: fromTrimmed),
              !hasPersistedState(forDeviceScope: toTrimmed) else {
            return false
        }

        let oldPrefix = "dev:\(fromTrimmed):"
        let newPrefix = "dev:\(toTrimmed):"

        if state.legacyOwnerDeviceScope == fromTrimmed {
            state.legacyOwnerDeviceScope = toTrimmed
        }

        var remappedKeys: [String: String] = [:]
        let oldKeys = Array(state.records.keys)
        for key in oldKeys {
            guard var rec = state.records[key] else { continue }
            if key.hasPrefix(oldPrefix) {
                let suffix = String(key.dropFirst(oldPrefix.count))
                let targetKey: String = {
                    if state.legacyOwnerDeviceScope == toTrimmed, !suffix.isEmpty, state.records[suffix] == nil {
                        return suffix
                    }
                    return newPrefix + suffix
                }()
                state.records.removeValue(forKey: key)
                rec.cardKey = targetKey
                rec.lastDeviceScope = toTrimmed
                state.records[targetKey] = rec
                remappedKeys[key] = targetKey
            } else if rec.lastDeviceScope == fromTrimmed {
                rec.lastDeviceScope = toTrimmed
                state.records[key] = rec
            }
        }

        let remapCardKey: (String) -> String = { k in
            if let mapped = remappedKeys[k] { return mapped }
            if k.hasPrefix(oldPrefix) {
                let suffix = String(k.dropFirst(oldPrefix.count))
                return (self.state.legacyOwnerDeviceScope == toTrimmed && !suffix.isEmpty)
                    ? suffix
                    : (newPrefix + suffix)
            }
            return k
        }

        if var allSlots = state.deviceSlotToCardKey, let oldMap = allSlots.removeValue(forKey: fromTrimmed) {
            var updatedMap: [String: String] = [:]
            for (slotKey, cardKey) in oldMap {
                updatedMap[slotKey] = remapCardKey(cardKey)
            }
            allSlots[toTrimmed] = updatedMap
            state.deviceSlotToCardKey = allSlots
            if state.legacyOwnerDeviceScope == toTrimmed {
                state.slotToCardKey = updatedMap
            }
        }
        if var simMap = state.deviceLastActiveSimRaw, let oldSim = simMap.removeValue(forKey: fromTrimmed) {
            simMap[toTrimmed] = oldSim
            state.deviceLastActiveSimRaw = simMap
        }
        if var obsMap = state.deviceLastObservedCardKey, let oldObs = obsMap.removeValue(forKey: fromTrimmed) {
            let mappedObs = remapCardKey(oldObs)
            obsMap[toTrimmed] = mappedObs
            state.deviceLastObservedCardKey = obsMap
            if state.legacyOwnerDeviceScope == toTrimmed {
                state.lastObservedCardKey = mappedObs
            }
        }

        if activeDeviceScope == fromTrimmed {
            activeDeviceScope = toTrimmed
        }
        markStateMutated()
        persist()
        return true
    }

    /// Switches the active MiFi device scope for per-device slot bindings and totals.
    /// When upgrading from pre-multi-device storage (`legacyOwnerDeviceScope == nil`), the first eligible legacy device
    /// (`canClaimLegacySlots == true`, i.e. non-`MU3353`) claims the unnamespaced `slotToCardKey` bindings seamlessly.
    /// On a fresh install containing only pure offline pre-configured `slot:*` records (zero sampled history),
    /// even the first `MU3353` safely migrates those pre-configured records into its own device namespace.
    public func setActiveDeviceScope(_ scope: String?, canClaimLegacySlots: Bool = true) {
        let trimmed = scope?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextScope = (trimmed?.isEmpty == false) ? trimmed : nil
        var persistedChanged = false

        if let s = nextScope, state.legacyOwnerDeviceScope == nil {
            if canClaimLegacySlots {
                let hasLegacyState = !state.slotToCardKey.isEmpty
                    || state.lastActiveSimRaw != nil
                    || state.lastObservedCardKey != nil
                    || state.records.keys.contains(where: { $0.hasPrefix("slot:") })
                if hasLegacyState {
                    state.legacyOwnerDeviceScope = s
                    var slotMaps = state.deviceSlotToCardKey ?? [:]
                    if slotMaps[s] == nil {
                        slotMaps[s] = state.slotToCardKey
                    }
                    state.deviceSlotToCardKey = slotMaps

                    if let lastSim = state.lastActiveSimRaw {
                        var simMap = state.deviceLastActiveSimRaw ?? [:]
                        if simMap[s] == nil {
                            simMap[s] = lastSim
                        }
                        state.deviceLastActiveSimRaw = simMap
                    }
                    if let lastObs = state.lastObservedCardKey {
                        var obsMap = state.deviceLastObservedCardKey ?? [:]
                        if obsMap[s] == nil {
                            obsMap[s] = lastObs
                        }
                        state.deviceLastObservedCardKey = obsMap
                    }
                    persistedChanged = true
                }
            } else if hasOnlyPureOfflinePreconfigState() {
                let preconfigKeys = Array(state.records.keys)
                for oldKey in preconfigKeys {
                    guard var rec = state.records.removeValue(forKey: oldKey) else { continue }
                    let newKey = "dev:\(s):\(oldKey)"
                    rec.cardKey = newKey
                    rec.lastDeviceScope = s
                    state.records[newKey] = rec
                }
                persistedChanged = true
            }
        }

        if reconcileCrossDevicePhysicalSlotBindings() {
            persistedChanged = true
        }

        if activeDeviceScope != nextScope {
            activeDeviceScope = nextScope
            markStateMutated()
        }
        if persistedChanged {
            markStateMutated()
            persist()
        }
    }

    /// Unbinds a physical SIM (`iccid:*`) from every other router's slot map when it is observed live on `keepingScope`,
    /// because one physical SIM card cannot simultaneously sit inside two routers.
    @discardableResult
    private func unbindPhysicalCardFromOtherDevices(_ cardKey: String, keepingScope: String?) -> Bool {
        guard cardKey.hasPrefix("iccid:") else { return false }
        var changed = false

        if var allDeviceSlots = state.deviceSlotToCardKey {
            var anyDeviceMapChanged = false
            for scope in Array(allDeviceSlots.keys) where scope != keepingScope {
                guard var otherMap = allDeviceSlots[scope] else { continue }
                let beforeCount = otherMap.count
                otherMap = otherMap.filter { $0.value != cardKey }
                if otherMap.count != beforeCount {
                    allDeviceSlots[scope] = otherMap
                    if state.legacyOwnerDeviceScope == scope {
                        state.slotToCardKey = otherMap
                    }
                    anyDeviceMapChanged = true
                    changed = true
                }
            }
            if anyDeviceMapChanged {
                state.deviceSlotToCardKey = allDeviceSlots
            }
        }

        if let active = keepingScope, state.legacyOwnerDeviceScope != active {
            let beforeLegacyCount = state.slotToCardKey.count
            state.slotToCardKey = state.slotToCardKey.filter { $0.value != cardKey }
            if state.slotToCardKey.count != beforeLegacyCount {
                changed = true
            }
        }

        return changed
    }

    /// Self-heals persisted stale cross-device slot bindings where a physical SIM (`iccid:*`)
    /// is still listed in an older device's slot map even though `record.lastDeviceScope` proves
    /// the card has already been moved to a different router.
    @discardableResult
    private func reconcileCrossDevicePhysicalSlotBindings() -> Bool {
        var changed = false

        if var allDeviceSlots = state.deviceSlotToCardKey {
            var anyDeviceMapChanged = false
            for scope in Array(allDeviceSlots.keys) {
                guard var slotMap = allDeviceSlots[scope] else { continue }
                let beforeCount = slotMap.count
                slotMap = slotMap.filter { _, boundCardKey in
                    guard boundCardKey.hasPrefix("iccid:"),
                          let ownerScope = state.records[boundCardKey]?.lastDeviceScope,
                          !ownerScope.isEmpty else {
                        return true
                    }
                    return ownerScope == scope
                }
                if slotMap.count != beforeCount {
                    allDeviceSlots[scope] = slotMap
                    if state.legacyOwnerDeviceScope == scope {
                        state.slotToCardKey = slotMap
                    }
                    anyDeviceMapChanged = true
                    changed = true
                }
            }
            if anyDeviceMapChanged {
                state.deviceSlotToCardKey = allDeviceSlots
            }
        }

        let legacyOwner = state.legacyOwnerDeviceScope
        let beforeLegacyCount = state.slotToCardKey.count
        state.slotToCardKey = state.slotToCardKey.filter { _, boundCardKey in
            guard boundCardKey.hasPrefix("iccid:"),
                  let ownerScope = state.records[boundCardKey]?.lastDeviceScope,
                  !ownerScope.isEmpty else {
                return true
            }
            return ownerScope == legacyOwner
        }
        if state.slotToCardKey.count != beforeLegacyCount {
            changed = true
        }

        return changed
    }

    private var currentSlotToCardKey: [String: String] {
        get {
            guard let scope = activeDeviceScope else { return state.slotToCardKey }
            return state.deviceSlotToCardKey?[scope] ?? [:]
        }
        set {
            guard let scope = activeDeviceScope else {
                state.slotToCardKey = newValue
                return
            }
            var all = state.deviceSlotToCardKey ?? [:]
            all[scope] = newValue
            state.deviceSlotToCardKey = all
            if state.legacyOwnerDeviceScope == scope {
                state.slotToCardKey = newValue
            }
        }
    }

    private var currentLastActiveSimRaw: String? {
        get {
            guard let scope = activeDeviceScope else { return state.lastActiveSimRaw }
            return state.deviceLastActiveSimRaw?[scope]
        }
        set {
            guard let scope = activeDeviceScope else {
                state.lastActiveSimRaw = newValue
                return
            }
            var all = state.deviceLastActiveSimRaw ?? [:]
            all[scope] = newValue
            state.deviceLastActiveSimRaw = all
            if state.legacyOwnerDeviceScope == scope {
                state.lastActiveSimRaw = newValue
            }
        }
    }

    private var currentLastObservedCardKey: String? {
        get {
            guard let scope = activeDeviceScope else { return state.lastObservedCardKey }
            return state.deviceLastObservedCardKey?[scope]
        }
        set {
            guard let scope = activeDeviceScope else {
                state.lastObservedCardKey = newValue
                return
            }
            var all = state.deviceLastObservedCardKey ?? [:]
            all[scope] = newValue
            state.deviceLastObservedCardKey = all
            if state.legacyOwnerDeviceScope == scope {
                state.lastObservedCardKey = newValue
            }
        }
    }

    private func markStateMutated() {
        stateRevision &+= 1
        resolvedReadCache = nil
    }

    private func persist(now: Date = Date()) {
        if let data = try? jsonEncoder.encode(state) {
            defaults.set(data, forKey: storageKey)
            hasPendingDiskFlush = false
            lastPersistedAt = now
        }
    }

    /// Flushes any coalesced idle timestamp update to `UserDefaults` (called on popover close, sleep, or app quit).
    public func flushIfNeeded(now: Date = Date()) {
        guard hasPendingDiskFlush else { return }
        persist(now: now)
    }

    /// Exposed for unit tests to verify idle dirty-write coalescing behavior.
    internal var hasPendingCoalescedWrite: Bool {
        hasPendingDiskFlush
    }

    private func civilDayInfo(for date: Date) -> CivilDayCache {
        let tz = calendar.timeZone
        let tzId = tz.identifier
        let tzOffset = tz.secondsFromGMT(for: date)
        if let cached = civilDayCache,
           cached.tzIdentifier == tzId,
           cached.tzOffsetSeconds == tzOffset,
           date >= cached.dayStart,
           date < cached.nextDayStart {
            return cached
        }
        let start = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400.0)
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        let info = CivilDayCache(
            tzIdentifier: tzId,
            tzOffsetSeconds: tzOffset,
            dayStart: start,
            nextDayStart: next,
            dayKey: y * 10_000 + m * 100 + d,
            monthKey: y * 100 + m
        )
        civilDayCache = info
        return info
    }

    private func cachedResolveCounters(for key: String, record: CardRecord, now: Date) -> ResolvedCounters {
        let dayInfo = civilDayInfo(for: now)
        if let cache = resolvedReadCache,
           cache.revision == stateRevision,
           cache.dayKey == dayInfo.dayKey,
           cache.tzIdentifier == dayInfo.tzIdentifier,
           cache.tzOffsetSeconds == dayInfo.tzOffsetSeconds,
           let hit = cache.resolvedByCardKey[key] {
            return hit
        }
        let resolved = resolveCounters(for: record, now: now)
        if resolvedReadCache == nil
            || resolvedReadCache?.revision != stateRevision
            || resolvedReadCache?.dayKey != dayInfo.dayKey
            || resolvedReadCache?.tzIdentifier != dayInfo.tzIdentifier
            || resolvedReadCache?.tzOffsetSeconds != dayInfo.tzOffsetSeconds {
            resolvedReadCache = ResolvedReadCache(
                revision: stateRevision,
                dayKey: dayInfo.dayKey,
                tzIdentifier: dayInfo.tzIdentifier,
                tzOffsetSeconds: dayInfo.tzOffsetSeconds,
                resolvedByCardKey: [key: resolved]
            )
        } else {
            resolvedReadCache?.resolvedByCardKey[key] = resolved
        }
        return resolved
    }

    // MARK: - Card Key & Civil Period Helpers

    public static func fallbackSlotKey(for sim: SimCardOption, scheme: SimSlotScheme) -> String {
        switch scheme {
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            return "slot:\(sim.rawValue)"
        case .dualSlot01:
            return "slot:dual01:\(sim.rawValue)"
        case .singlePhysical:
            return "slot:single:\(sim.rawValue)"
        }
    }

    public static func slotBindingKey(for sim: SimCardOption, scheme: SimSlotScheme) -> String {
        switch scheme {
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            return sim.rawValue
        case .dualSlot01:
            return "dual01:\(sim.rawValue)"
        case .singlePhysical:
            return "single:\(sim.rawValue)"
        }
    }

    /// Resolves canonical ledger key:
    /// - Built-in eSIM (`0` / `1` / `2` on F50 Pro / V50): stable slot key (`slot:0` / `slot:1` / `slot:2`) so profile refresh never orphans quota.
    /// - Physical SIM on `.f50ProDualPhysicalAndEsim` / `.v50SinglePhysicalAndEsim`: `iccid:<sha256_prefix16>` when valid ICCID (`>= 10` chars) is ready; `nil` during transient empty ICCID on init.
    /// - `.dualSlot01` / `.singlePhysical`: `iccid:<sha256_prefix16>` when valid ICCID is ready; otherwise falls back to namespaced slot key (`slot:dual01:*` / `slot:single:*`) so cloud SIMs or firmwares omitting ICCID still accumulate traffic cleanly.
    public static func canonicalCardKey(
        sim: SimCardOption,
        iccid: String,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim
    ) -> String? {
        if sim.isBuiltInESIM(for: scheme) {
            return fallbackSlotKey(for: sim, scheme: scheme)
        }
        let trimmed = iccid.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 10 {
            return "iccid:\(ZteCrypto.shortCardHash(trimmed))"
        }
        switch scheme {
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            return nil
        case .dualSlot01, .singlePhysical:
            return fallbackSlotKey(for: sim, scheme: scheme)
        }
    }

    private func effectiveFallbackSlotKey(for sim: SimCardOption, scheme: SimSlotScheme) -> String {
        let base = Self.fallbackSlotKey(for: sim, scheme: scheme)
        guard let scope = activeDeviceScope else { return base }
        if state.legacyOwnerDeviceScope == scope {
            return base
        }
        return "dev:\(scope):\(base)"
    }

    private func effectiveCanonicalCardKey(
        sim: SimCardOption,
        iccid: String,
        scheme: SimSlotScheme
    ) -> String? {
        if sim.isBuiltInESIM(for: scheme) {
            return effectiveFallbackSlotKey(for: sim, scheme: scheme)
        }
        let trimmed = iccid.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 10 {
            return "iccid:\(ZteCrypto.shortCardHash(trimmed))"
        }
        switch scheme {
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            return nil
        case .dualSlot01, .singlePhysical:
            return effectiveFallbackSlotKey(for: sim, scheme: scheme)
        }
    }

    private func storageKeyForOption(_ option: SimCardOption, scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim) -> String {
        if option.isBuiltInESIM(for: scheme) {
            return effectiveFallbackSlotKey(for: option, scheme: scheme)
        }
        let bindingKey = Self.slotBindingKey(for: option, scheme: scheme)
        if let bound = currentSlotToCardKey[bindingKey] {
            return bound
        }
        return effectiveFallbackSlotKey(for: option, scheme: scheme)
    }

    private func defaultSimOption(for scheme: SimSlotScheme) -> SimCardOption {
        switch scheme {
        case .singlePhysical, .v50SinglePhysicalAndEsim:
            return recordedLastActiveSim ?? .sim1
        case .dualSlot01, .f50ProDualPhysicalAndEsim:
            return lastActiveSim
        }
    }

    public func dayStart(for date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    public func monthStart(for date: Date) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        var target = DateComponents()
        target.year = comps.year
        target.month = comps.month
        target.day = 1
        target.hour = 0
        target.minute = 0
        target.second = 0
        return calendar.date(from: target) ?? dayStart(for: date)
    }

    public func billingCycleStart(for date: Date, resetDay: Int) -> Date {
        let clampedDay = min(28, max(1, resetDay))
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return date
        }

        var targetComps = DateComponents()
        targetComps.year = year
        targetComps.month = month
        targetComps.day = clampedDay
        targetComps.hour = 0
        targetComps.minute = 0
        targetComps.second = 0

        guard let thisMonthReset = calendar.date(from: targetComps) else {
            return date
        }
        if day >= clampedDay {
            return thisMonthReset
        } else {
            return calendar.date(byAdding: .month, value: -1, to: thisMonthReset) ?? thisMonthReset
        }
    }

    public func dayKey(for date: Date) -> Int {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return y * 10_000 + m * 100 + d
    }

    public func monthKey(for date: Date) -> Int {
        let comps = calendar.dateComponents([.year, .month], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        return y * 100 + m
    }

    public func cycleKey(for date: Date, resetDay: Int) -> Int {
        dayKey(for: billingCycleStart(for: date, resetDay: resetDay))
    }

    private struct ResolvedCounters {
        var cycleBytes: UInt64
        var monthBytes: UInt64
        var dayBytes: UInt64
        var cycleRolledOver: Bool
        var monthRolledOver: Bool
        var dayRolledOver: Bool
        var hasPossibleGap: Bool
        var lastGapAt: Date?
    }

    /// Evaluates a `CardRecord` at `now` without mutating storage, seamlessly migrating legacy `v1.0.6` records
    /// that lacked `storedCycleKey`, `monthlyUsedBytes`/`storedMonthKey`, or `storedDayKey`.
    private func resolveCounters(for rec: CardRecord, now: Date) -> ResolvedCounters {
        let curCycleKey = cycleKey(for: now, resetDay: rec.resetDay)
        let prevCycleKey = rec.storedCycleKey ?? dayKey(for: rec.storedCycleStart)
        let cycleRolled = curCycleKey > prevCycleKey
        let effectiveCycle: UInt64 = cycleRolled ? 0 : rec.usedBytes
        let hasPossibleGap = !cycleRolled && (rec.gapCycleKey == curCycleKey)
        let activeGapAt: Date? = hasPossibleGap ? rec.lastGapAt : nil

        let curMonthKey = monthKey(for: now)
        let monthRolled: Bool
        let effectiveMonth: UInt64
        if let prevMonthKey = rec.storedMonthKey {
            monthRolled = curMonthKey > prevMonthKey
            effectiveMonth = monthRolled ? 0 : (rec.monthlyUsedBytes ?? 0)
        } else {
            // Legacy migration (`v1.0.6` / pre-month-key records): inherit `usedBytes` if the active cycle started in this calendar month
            // or the last sample occurred in this calendar month while the cycle has not rolled over.
            let sampleInCurMonth = rec.lastSampleAt.map { monthKey(for: $0) == curMonthKey } ?? false
            if !cycleRolled && ((prevCycleKey / 100) == curMonthKey || sampleInCurMonth) {
                monthRolled = false
                effectiveMonth = rec.usedBytes
            } else {
                monthRolled = true
                effectiveMonth = 0
            }
        }

        let curDayKey = dayKey(for: now)
        let prevDayKey: Int? = rec.storedDayKey ?? rec.storedDayStart.map { dayKey(for: $0) }
        let dayRolled: Bool
        let rawDay: UInt64
        if let pd = prevDayKey {
            dayRolled = curDayKey > pd
            rawDay = dayRolled ? 0 : (rec.dailyUsedBytes ?? 0)
        } else {
            dayRolled = true
            rawDay = 0
        }
        let effectiveDay = min(rawDay, effectiveMonth)

        return ResolvedCounters(
            cycleBytes: effectiveCycle,
            monthBytes: effectiveMonth,
            dayBytes: effectiveDay,
            cycleRolledOver: cycleRolled,
            monthRolledOver: monthRolled,
            dayRolledOver: dayRolled,
            hasPossibleGap: hasPossibleGap,
            lastGapAt: activeGapAt
        )
    }

    /// Settles elapsed cycle, month, and day rollovers in-place on `rec` (and self-heals future keys if system clock stepped backward).
    @discardableResult
    private func settlePeriodRollovers(_ rec: inout CardRecord, now: Date) -> ResolvedCounters {
        let resolved = resolveCounters(for: rec, now: now)
        rec.usedBytes = resolved.cycleBytes
        rec.monthlyUsedBytes = resolved.monthBytes
        rec.dailyUsedBytes = resolved.dayBytes
        if !resolved.hasPossibleGap {
            rec.gapCycleKey = nil
            rec.lastGapAt = nil
        }

        rec.storedCycleStart = billingCycleStart(for: now, resetDay: rec.resetDay)
        rec.storedCycleKey = cycleKey(for: now, resetDay: rec.resetDay)
        rec.storedMonthKey = monthKey(for: now)
        rec.storedDayKey = dayKey(for: now)
        rec.storedDayStart = dayStart(for: now)
        return resolved
    }

    private static func periodCreditForMonotonicDelta(
        delta: UInt64,
        periodStart: Date,
        prevSampleAt: Date?,
        now: Date
    ) -> UInt64 {
        guard let prevAt = prevSampleAt else { return 0 }
        if prevAt >= periodStart {
            return delta
        }
        if now >= periodStart && periodStart.timeIntervalSince(prevAt) <= liveBoundaryToleranceSeconds {
            return delta
        }
        return 0
    }

    private static func periodCreditForConfirmedDrop(
        current: UInt64,
        postDropDelta: UInt64,
        isZeroStart: Bool,
        periodStart: Date,
        prevSampleAt: Date?,
        firstDropSampleAt: Date?,
        now: Date
    ) -> UInt64 {
        let anchoredInPeriod = (prevSampleAt != nil && prevSampleAt! >= periodStart)
        if isZeroStart && anchoredInPeriod {
            // Causal proof: pre-drop sample was inside `periodStart...now`, so the reset to `0` and all `current` bytes occurred inside this period.
            return current
        }
        let liveBoundaryCross = (prevSampleAt != nil && prevSampleAt! < periodStart && now >= periodStart && periodStart.timeIntervalSince(prevSampleAt!) <= liveBoundaryToleranceSeconds)
        let firstDropInPeriod = (firstDropSampleAt != nil && firstDropSampleAt! >= periodStart)
        let firstDropBoundaryCross = (firstDropSampleAt != nil && firstDropSampleAt! < periodStart && now >= periodStart && periodStart.timeIntervalSince(firstDropSampleAt!) <= liveBoundaryToleranceSeconds)
        if anchoredInPeriod || liveBoundaryCross || firstDropInPeriod || firstDropBoundaryCross {
            return postDropDelta
        }
        return 0
    }

    // MARK: - Live Telemetry Ingestion

    public func ingestReading(
        sim: SimCardOption?,
        iccid: String,
        modemMainState: String,
        isSwitchingSim: Bool,
        rxBytes: UInt64?,
        txBytes: UInt64?,
        monthlyTimeSeconds: UInt64?,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) {
        // Gate strictly on ready modem, idle switch state, and valid rx+tx UInt64 values
        guard !isSwitchingSim,
              modemMainState == "modem_init_complete",
              let sim = sim,
              let rx = rxBytes,
              let tx = txBytes,
              let cardKey = effectiveCanonicalCardKey(sim: sim, iccid: iccid, scheme: scheme) else {
            return
        }

        let current = rx &+ tx
        let todayStart = dayStart(for: now)
        let curMonthStart = monthStart(for: now)
        let isFirstEverCard = (currentLastObservedCardKey == nil)
        let previousCardKey = currentLastObservedCardKey
        let fallbackSlotKey = effectiveFallbackSlotKey(for: sim, scheme: scheme)
        var migratedFromLiveFallbackSlot = false

        // Migrate or merge any offline pre-configured quota/calibration (or live pre-ICCID slot record) once real ICCID arrives
        var structuralChange = false
        if fallbackSlotKey != cardKey, let preconfig = state.records.removeValue(forKey: fallbackSlotKey) {
            structuralChange = true
            if var existing = state.records[cardKey] {
                settlePeriodRollovers(&existing, now: now)
                if preconfig.hasPendingQuotaEdit == true {
                    existing.quotaGB = preconfig.quotaGB
                    existing.resetDay = preconfig.resetDay
                    let updatedCycleKey = cycleKey(for: now, resetDay: existing.resetDay)
                    if existing.gapCycleKey != nil {
                        existing.gapCycleKey = updatedCycleKey
                    }
                    existing.storedCycleStart = billingCycleStart(for: now, resetDay: existing.resetDay)
                    existing.storedCycleKey = updatedCycleKey
                }
                if preconfig.hasPendingUsageEdit == true {
                    let preResolved = resolveCounters(for: preconfig, now: now)
                    if preResolved.cycleBytes == 0 && preResolved.monthBytes == 0 {
                        existing.usedBytes = 0
                        existing.monthlyUsedBytes = 0
                        existing.dailyUsedBytes = 0
                    } else {
                        applyCalibratedTargetBytes(preResolved.cycleBytes, to: &existing, now: now)
                    }
                    existing.gapCycleKey = nil
                    existing.lastGapAt = nil
                    existing.needsReanchor = true
                }
                existing.hasPendingQuotaEdit = nil
                existing.hasPendingUsageEdit = nil
                let existingFromDifferentDevice: Bool = {
                    guard let curScope = activeDeviceScope else { return false }
                    if let prevScope = existing.lastDeviceScope {
                        return prevScope != curScope
                    }
                    return state.legacyOwnerDeviceScope != curScope
                }()
                if !existingFromDifferentDevice && previousCardKey == fallbackSlotKey && preconfig.hasPendingUsageEdit != true && !existing.needsReanchor {
                    migratedFromLiveFallbackSlot = true
                    // Preserve any confirmed net delta (e.g. reboot or cross-midnight usage) accumulated while ICCID was temporarily absent
                    if let preSampleAt = preconfig.lastSampleAt {
                        let preResolved = resolveCounters(for: preconfig, now: now)
                        let existingCycleStart = billingCycleStart(for: now, resetDay: existing.resetDay)
                        let existingPrevSampleAt = existing.lastSampleAt
                        if preconfig.lastRawBytes < existing.lastRawBytes {
                            existing.usedBytes = Self.saturatingAdd(existing.usedBytes, preResolved.cycleBytes)
                            existing.monthlyUsedBytes = Self.saturatingAdd(existing.monthlyUsedBytes ?? 0, preResolved.monthBytes)
                            existing.dailyUsedBytes = min(
                                Self.saturatingAdd(existing.dailyUsedBytes ?? 0, preResolved.dayBytes),
                                existing.monthlyUsedBytes ?? 0
                            )
                            if preResolved.hasPossibleGap || (existingPrevSampleAt != nil && existingPrevSampleAt! >= existingCycleStart) {
                                existing.gapCycleKey = existing.storedCycleKey ?? cycleKey(for: now, resetDay: existing.resetDay)
                                existing.lastGapAt = preResolved.lastGapAt ?? preconfig.firstDropSampleAt ?? preSampleAt
                            }
                            existing.lastRawBytes = preconfig.lastRawBytes
                            existing.lastRawTime = preconfig.lastRawTime
                            existing.lastSampleAt = preSampleAt
                            existing.firstDropSampleAt = preconfig.firstDropSampleAt
                            existing.pendingDropCount = preconfig.pendingDropCount
                            existing.pendingDropBytes = preconfig.pendingDropBytes
                            existing.pendingDropTime = preconfig.pendingDropTime
                        } else if preResolved.cycleBytes > 0 || preResolved.monthBytes > 0 || preResolved.dayBytes > 0 || preResolved.hasPossibleGap {
                            let gap = preconfig.lastRawBytes - existing.lastRawBytes
                            let cycleCredit = max(
                                Self.periodCreditForMonotonicDelta(delta: gap, periodStart: existingCycleStart, prevSampleAt: existing.lastSampleAt, now: preSampleAt),
                                preResolved.cycleBytes
                            )
                            let monthCredit = max(
                                Self.periodCreditForMonotonicDelta(delta: gap, periodStart: curMonthStart, prevSampleAt: existing.lastSampleAt, now: preSampleAt),
                                preResolved.monthBytes
                            )
                            let dayCredit = max(
                                Self.periodCreditForMonotonicDelta(delta: gap, periodStart: todayStart, prevSampleAt: existing.lastSampleAt, now: preSampleAt),
                                preResolved.dayBytes
                            )
                            existing.usedBytes = Self.saturatingAdd(existing.usedBytes, cycleCredit)
                            existing.monthlyUsedBytes = Self.saturatingAdd(existing.monthlyUsedBytes ?? 0, monthCredit)
                            existing.dailyUsedBytes = min(
                                Self.saturatingAdd(existing.dailyUsedBytes ?? 0, dayCredit),
                                existing.monthlyUsedBytes ?? 0
                            )
                            if preResolved.hasPossibleGap {
                                existing.gapCycleKey = existing.storedCycleKey ?? cycleKey(for: now, resetDay: existing.resetDay)
                                existing.lastGapAt = preResolved.lastGapAt ?? existing.lastGapAt
                            }
                            existing.lastRawBytes = preconfig.lastRawBytes
                            existing.lastRawTime = preconfig.lastRawTime
                            existing.lastSampleAt = preSampleAt
                            existing.firstDropSampleAt = preconfig.firstDropSampleAt
                            existing.pendingDropCount = preconfig.pendingDropCount
                            existing.pendingDropBytes = preconfig.pendingDropBytes
                            existing.pendingDropTime = preconfig.pendingDropTime
                        }
                    }
                }
                state.records[cardKey] = existing
            } else {
                var migrated = preconfig
                migrated.cardKey = cardKey
                if previousCardKey == fallbackSlotKey && preconfig.lastSampleAt != nil && preconfig.needsReanchor == false {
                    migratedFromLiveFallbackSlot = true
                    state.records[cardKey] = migrated
                } else {
                    let preResolved = settlePeriodRollovers(&migrated, now: now)
                    if !preResolved.cycleRolledOver && isFirstEverCard && preconfig.hasPendingUsageEdit != true {
                        migrated.usedBytes = current
                        migrated.monthlyUsedBytes = current
                        migrated.dailyUsedBytes = 0
                    }
                    migrated.gapCycleKey = nil
                    migrated.lastGapAt = nil
                    migrated.lastRawBytes = current
                    migrated.lastRawTime = monthlyTimeSeconds
                    migrated.lastSampleAt = now
                    migrated.firstDropSampleAt = nil
                    migrated.needsReanchor = false
                    migrated.pendingDropCount = 0
                    migrated.pendingDropBytes = nil
                    migrated.pendingDropTime = nil
                    migrated.hasPendingQuotaEdit = nil
                    migrated.hasPendingUsageEdit = nil
                    state.records[cardKey] = migrated
                }
            }
        }

        // If a physical SIM was moved from one physical tray to the other within the same device & slot scheme namespace, unbind the old tray slot first
        let bindingKey = Self.slotBindingKey(for: sim, scheme: scheme)
        var slotMap = currentSlotToCardKey
        for (slotKey, boundKey) in slotMap where boundKey == cardKey && slotKey != bindingKey {
            let sameNamespace: Bool = {
                switch scheme {
                case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
                    return !slotKey.contains(":")
                case .dualSlot01:
                    return slotKey.hasPrefix("dual01:")
                case .singlePhysical:
                    return slotKey.hasPrefix("single:")
                }
            }()
            if sameNamespace {
                slotMap.removeValue(forKey: slotKey)
                structuralChange = true
            }
        }
        if slotMap[bindingKey] != cardKey {
            slotMap[bindingKey] = cardKey
            structuralChange = true
        }
        if structuralChange {
            currentSlotToCardKey = slotMap
        }
        if unbindPhysicalCardFromOtherDevices(cardKey, keepingScope: activeDeviceScope) {
            structuralChange = true
        }
        if currentLastActiveSimRaw != sim.rawValue {
            currentLastActiveSimRaw = sim.rawValue
            structuralChange = true
        }

        guard var record = state.records[cardKey] else {
            let cycleStart = billingCycleStart(for: now, resetDay: 1)
            let initialUsed: UInt64 = isFirstEverCard ? current : 0
            let created = CardRecord(
                cardKey: cardKey,
                simOptionRaw: sim.rawValue,
                usedBytes: initialUsed,
                storedCycleKey: cycleKey(for: now, resetDay: 1),
                monthlyUsedBytes: initialUsed,
                storedMonthKey: monthKey(for: now),
                dailyUsedBytes: 0,
                storedDayKey: dayKey(for: now),
                storedDayStart: todayStart,
                lastRawBytes: current,
                lastRawTime: monthlyTimeSeconds,
                lastSampleAt: now,
                firstDropSampleAt: nil,
                quotaGB: 0,
                resetDay: 1,
                storedCycleStart: cycleStart,
                pendingDropCount: 0,
                needsReanchor: false,
                lastDeviceScope: activeDeviceScope
            )
            state.records[cardKey] = created
            currentLastObservedCardKey = cardKey
            markStateMutated()
            persist(now: now)
            return
        }

        let recordBefore = record
        let movedAcrossDevices: Bool = {
            guard let curScope = activeDeviceScope else { return false }
            if let prevScope = record.lastDeviceScope {
                return prevScope != curScope
            }
            return state.legacyOwnerDeviceScope != curScope
        }()
        record.simOptionRaw = sim.rawValue
        record.lastDeviceScope = activeDeviceScope
        let prevSampleAt = record.lastSampleAt
        let curCycleStart = billingCycleStart(for: now, resetDay: record.resetDay)

        // Built-in eSIM pre-configured with quota (without usage calibration) before first-ever connection
        // imports the initial device counter consistently with physical SIMs.
        let hadFirstConnectQuotaOnly = isFirstEverCard
            && !movedAcrossDevices
            && record.hasPendingQuotaEdit == true
            && record.hasPendingUsageEdit != true

        // Settle cycle, month, and day rollovers orthogonally WITHOUT returning early, so live midnight deltas
        // and enclosing calendar-month bytes on custom `resetDay` (`2...28`) are never dropped.
        settlePeriodRollovers(&record, now: now)

        if hadFirstConnectQuotaOnly {
            record.usedBytes = current
            record.monthlyUsedBytes = current
            record.dailyUsedBytes = 0
        }
        record.hasPendingQuotaEdit = nil
        record.hasPendingUsageEdit = nil

        // Card switch (manual or `dual_sim_smart_switch`), cross-router SIM move, or offline calibration re-anchor: anchor only (`delta = 0`)
        if movedAcrossDevices || (previousCardKey != cardKey && !migratedFromLiveFallbackSlot) || record.needsReanchor {
            record.lastRawBytes = current
            record.lastRawTime = monthlyTimeSeconds
            record.lastSampleAt = now
            record.firstDropSampleAt = nil
            record.pendingDropCount = 0
            record.pendingDropBytes = nil
            record.pendingDropTime = nil
            record.needsReanchor = false
            state.records[cardKey] = record
            currentLastObservedCardKey = cardKey
            markStateMutated()
            persist(now: now)
            return
        }

        // Reject transient `0` modem glitch when `flux_monthly_time` did NOT drop
        if current == 0,
           record.lastRawBytes > 0,
           let curTime = monthlyTimeSeconds,
           let prevTime = record.lastRawTime,
           prevTime > 0,
           curTime >= prevTime {
            return
        }

        let timeDropped: Bool = {
            if let curT = monthlyTimeSeconds, let prevT = record.lastRawTime {
                return curT < prevT
            }
            return false
        }()

        if current < record.lastRawBytes || timeDropped {
            let droppedFurther: Bool = {
                guard record.pendingDropCount >= 1 else { return false }
                if let prevDropBytes = record.pendingDropBytes, current < prevDropBytes {
                    return true
                }
                if let curT = monthlyTimeSeconds, let prevDropT = record.pendingDropTime, curT < prevDropT {
                    return true
                }
                return false
            }()

            if record.pendingDropCount == 0 || droppedFurther {
                record.pendingDropCount = 1
                record.pendingDropBytes = current
                record.pendingDropTime = monthlyTimeSeconds
                record.firstDropSampleAt = now
            } else {
                // Confirmed discontinuity across 2 consecutive non-decreasing polls on the new segment:
                // Only accumulate full `current` when provably a fresh zero-start counter reset inside the period;
                // for partial NVRAM checkpoint rollbacks (e.g. 100 GiB -> 95 GiB -> 96 GiB),
                // accumulate only the newly observed post-recovery delta (`96 - 95 = 1 GiB`) and re-anchor.
                let firstDropBytes = record.pendingDropBytes ?? current
                let firstDropTime = record.pendingDropTime ?? monthlyTimeSeconds
                let firstDropAt = record.firstDropSampleAt
                let isZeroStart = Self.isConfirmedZeroStartReset(
                    previousRawBytes: record.lastRawBytes,
                    previousRawTime: record.lastRawTime,
                    previousSampleAt: prevSampleAt,
                    firstDropBytes: firstDropBytes,
                    firstDropTime: firstDropTime,
                    confirmedBytes: current,
                    confirmedTime: monthlyTimeSeconds,
                    now: now
                )
                let postDropDelta: UInt64 = current >= firstDropBytes ? (current - firstDropBytes) : 0

                let cycleCredit = Self.periodCreditForConfirmedDrop(
                    current: current,
                    postDropDelta: postDropDelta,
                    isZeroStart: isZeroStart,
                    periodStart: curCycleStart,
                    prevSampleAt: prevSampleAt,
                    firstDropSampleAt: firstDropAt,
                    now: now
                )
                let monthCredit = Self.periodCreditForConfirmedDrop(
                    current: current,
                    postDropDelta: postDropDelta,
                    isZeroStart: isZeroStart,
                    periodStart: curMonthStart,
                    prevSampleAt: prevSampleAt,
                    firstDropSampleAt: firstDropAt,
                    now: now
                )
                let dayCredit = Self.periodCreditForConfirmedDrop(
                    current: current,
                    postDropDelta: postDropDelta,
                    isZeroStart: isZeroStart,
                    periodStart: todayStart,
                    prevSampleAt: prevSampleAt,
                    firstDropSampleAt: firstDropAt,
                    now: now
                )

                record.usedBytes = Self.saturatingAdd(record.usedBytes, cycleCredit)
                record.monthlyUsedBytes = Self.saturatingAdd(record.monthlyUsedBytes ?? 0, monthCredit)
                record.dailyUsedBytes = min(
                    Self.saturatingAdd(record.dailyUsedBytes ?? 0, dayCredit),
                    record.monthlyUsedBytes ?? 0
                )

                let anchoredInCycle = (prevSampleAt != nil && prevSampleAt! >= curCycleStart)
                let preRebootBlindSeconds: TimeInterval = {
                    guard let prevAt = prevSampleAt else { return 0 }
                    let refAt = firstDropAt ?? now
                    let elapsed = max(0, refAt.timeIntervalSince(prevAt))
                    let upAfterReset = Double(firstDropTime ?? monthlyTimeSeconds ?? 0)
                    return max(0, elapsed - upAfterReset)
                }()
                let missedPostResetInCurCycle = !anchoredInCycle
                    && (firstDropAt ?? now) >= curCycleStart
                    && firstDropBytes > 0
                    && cycleCredit < current

                let shouldMarkCycleGap: Bool = {
                    if anchoredInCycle {
                        if !isZeroStart {
                            return true
                        }
                        return preRebootBlindSeconds > Double(Self.maxFreshResetUptimeSeconds)
                    }
                    return missedPostResetInCurCycle
                }()
                if shouldMarkCycleGap {
                    record.gapCycleKey = record.storedCycleKey ?? cycleKey(for: now, resetDay: record.resetDay)
                    record.lastGapAt = firstDropAt ?? now
                }

                record.lastRawBytes = current
                record.lastRawTime = monthlyTimeSeconds
                record.lastSampleAt = now
                record.firstDropSampleAt = nil
                record.pendingDropCount = 0
                record.pendingDropBytes = nil
                record.pendingDropTime = nil
            }
        } else {
            let delta = current - record.lastRawBytes
            let cycleDelta = Self.periodCreditForMonotonicDelta(
                delta: delta,
                periodStart: curCycleStart,
                prevSampleAt: prevSampleAt,
                now: now
            )
            let monthDelta = Self.periodCreditForMonotonicDelta(
                delta: delta,
                periodStart: curMonthStart,
                prevSampleAt: prevSampleAt,
                now: now
            )
            let dayDelta = Self.periodCreditForMonotonicDelta(
                delta: delta,
                periodStart: todayStart,
                prevSampleAt: prevSampleAt,
                now: now
            )
            record.usedBytes = Self.saturatingAdd(record.usedBytes, cycleDelta)
            record.monthlyUsedBytes = Self.saturatingAdd(record.monthlyUsedBytes ?? 0, monthDelta)
            record.dailyUsedBytes = min(
                Self.saturatingAdd(record.dailyUsedBytes ?? 0, dayDelta),
                record.monthlyUsedBytes ?? 0
            )
            record.lastRawBytes = current
            record.lastRawTime = monthlyTimeSeconds
            record.lastSampleAt = now
            record.firstDropSampleAt = nil
            record.pendingDropCount = 0
            record.pendingDropBytes = nil
            record.pendingDropTime = nil
        }

        let meaningfulChange = structuralChange
            || currentLastObservedCardKey != cardKey
            || record.simOptionRaw != recordBefore.simOptionRaw
            || record.lastDeviceScope != recordBefore.lastDeviceScope
            || record.usedBytes != recordBefore.usedBytes
            || record.monthlyUsedBytes != recordBefore.monthlyUsedBytes
            || record.dailyUsedBytes != recordBefore.dailyUsedBytes
            || record.lastRawBytes != recordBefore.lastRawBytes
            || record.storedCycleKey != recordBefore.storedCycleKey
            || record.storedMonthKey != recordBefore.storedMonthKey
            || record.storedDayKey != recordBefore.storedDayKey
            || record.pendingDropCount != recordBefore.pendingDropCount
            || record.pendingDropBytes != recordBefore.pendingDropBytes
            || record.pendingDropTime != recordBefore.pendingDropTime
            || record.needsReanchor != recordBefore.needsReanchor
            || record.hasPendingQuotaEdit != recordBefore.hasPendingQuotaEdit
            || record.hasPendingUsageEdit != recordBefore.hasPendingUsageEdit
            || record.gapCycleKey != recordBefore.gapCycleKey
            || record.lastGapAt != recordBefore.lastGapAt

        state.records[cardKey] = record
        currentLastObservedCardKey = cardKey
        if meaningfulChange {
            markStateMutated()
            persist(now: now)
        } else {
            hasPendingDiskFlush = true
            if let lastFlush = lastPersistedAt {
                if abs(now.timeIntervalSince(lastFlush)) >= Self.idlePersistIntervalSeconds {
                    persist(now: now)
                }
            } else {
                persist(now: now)
            }
        }
    }

    // MARK: - Queries & Local Mutations

    public var recordedLastActiveSim: SimCardOption? {
        guard let raw = currentLastActiveSimRaw else { return nil }
        return SimCardOption(rawValue: raw)
    }

    public var lastActiveSim: SimCardOption {
        recordedLastActiveSim ?? .sim2
    }

    public func hasRecord(for card: SimCardOption, scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim) -> Bool {
        state.records[storageKeyForOption(card, scheme: scheme)] != nil
    }

    /// Returns `true` when the target card is awaiting a 2nd consecutive poll to confirm a router reboot / counter drop.
    public func hasPendingDropConfirmation(
        for card: SimCardOption?,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim
    ) -> Bool {
        let target = card ?? defaultSimOption(for: scheme)
        guard let rec = state.records[storageKeyForOption(target, scheme: scheme)] else { return false }
        return rec.pendingDropCount >= 1
    }

    public func summary(
        for card: SimCardOption?,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        liveDeviceRawBytes: UInt64? = nil,
        now: Date = Date()
    ) -> SimTrafficSummary {
        let target = card ?? defaultSimOption(for: scheme)
        let key = storageKeyForOption(target, scheme: scheme)
        if let rec = state.records[key] {
            let resolved = cachedResolveCounters(for: key, record: rec, now: now)
            let devBytes = liveDeviceRawBytes ?? rec.lastRawBytes
            return SimTrafficSummary(
                cardLabel: target.shortTitle(for: scheme),
                usedBytes: resolved.cycleBytes,
                dailyUsedBytes: resolved.dayBytes,
                deviceCounterBytes: devBytes,
                quotaGB: rec.quotaGB,
                resetDay: rec.resetDay,
                hasPossibleGap: resolved.hasPossibleGap,
                lastGapAt: resolved.lastGapAt
            )
        }
        return SimTrafficSummary(
            cardLabel: target.shortTitle(for: scheme),
            usedBytes: 0,
            dailyUsedBytes: 0,
            deviceCounterBytes: liveDeviceRawBytes ?? 0,
            quotaGB: 0,
            resetDay: 1
        )
    }

    public func saveQuota(
        for card: SimCardOption,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        quotaGB: Double,
        resetDay: Int,
        now: Date = Date()
    ) {
        let clampedDay = min(28, max(1, resetDay))
        let cleanQuota = Self.sanitizeGB(quotaGB)
        let key = storageKeyForOption(card, scheme: scheme)
        let fallbackKey = effectiveFallbackSlotKey(for: card, scheme: scheme)
        let newCycle = billingCycleStart(for: now, resetDay: clampedDay)
        let newCycleKey = cycleKey(for: now, resetDay: clampedDay)
        let todayStart = dayStart(for: now)

        if var rec = state.records[key] {
            // Settle any elapsed rollovers under the previous `resetDay` BEFORE updating `storedCycleStart`/`storedCycleKey`,
            // so editing quota on an inactive card in a new month never resurrects last month's `usedBytes`.
            let settled = settlePeriodRollovers(&rec, now: now)
            if settled.cycleRolledOver {
                rec.firstDropSampleAt = nil
                rec.pendingDropCount = 0
                rec.pendingDropBytes = nil
                rec.pendingDropTime = nil
                rec.gapCycleKey = nil
                rec.lastGapAt = nil
                rec.needsReanchor = true
            } else if rec.gapCycleKey != nil {
                rec.gapCycleKey = newCycleKey
            }
            rec.quotaGB = cleanQuota
            rec.resetDay = clampedDay
            // Preserve `usedBytes`, `monthlyUsedBytes`, and `dailyUsedBytes` on mid-month `resetDay` edit
            rec.storedCycleStart = newCycle
            rec.storedCycleKey = newCycleKey
            if (key == fallbackKey && !card.isBuiltInESIM(for: scheme)) || (currentLastObservedCardKey == nil && rec.lastSampleAt == nil) {
                rec.hasPendingQuotaEdit = true
            }
            state.records[key] = rec
        } else {
            state.records[key] = CardRecord(
                cardKey: key,
                simOptionRaw: card.rawValue,
                usedBytes: 0,
                storedCycleKey: newCycleKey,
                monthlyUsedBytes: 0,
                storedMonthKey: monthKey(for: now),
                dailyUsedBytes: 0,
                storedDayKey: dayKey(for: now),
                storedDayStart: todayStart,
                lastRawBytes: 0,
                lastRawTime: nil,
                quotaGB: cleanQuota,
                resetDay: clampedDay,
                storedCycleStart: newCycle,
                pendingDropCount: 0,
                needsReanchor: true,
                hasPendingQuotaEdit: true,
                lastDeviceScope: activeDeviceScope
            )
        }
        markStateMutated()
        persist(now: now)
    }

    /// Updates `rec.usedBytes` (`cycle`) and `rec.monthlyUsedBytes` (`calendar month`) via interval conservation,
    /// preserving `dailyUsedBytes` unless clamped down to satisfy `daily <= monthly`.
    private func applyCalibratedTargetBytes(_ targetBytes: UInt64, to rec: inout CardRecord, now: Date) {
        let oldCycle = rec.usedBytes
        let oldMonthly = rec.monthlyUsedBytes ?? oldCycle
        let curMonthStartKey = monthKey(for: now) * 100 + 1
        let curCycleStartKey = cycleKey(for: now, resetDay: rec.resetDay)

        let newMonthly: UInt64
        if curCycleStartKey == curMonthStartKey {
            newMonthly = targetBytes
        } else if curMonthStartKey < curCycleStartKey {
            // e.g. Dec 15..31 (`resetDay = 15`): preserve Dec 1..14 prefix bytes (`oldMonthly - oldCycle`)
            let preCycleMonth: UInt64 = oldMonthly >= oldCycle ? (oldMonthly - oldCycle) : 0
            newMonthly = Self.saturatingAdd(preCycleMonth, targetBytes)
        } else {
            // e.g. Dec 1..14 (`resetDay = 15`, cycle started Nov 15): subtract Nov 15..30 prefix (`oldCycle - oldMonthly`)
            let preMonthCycle: UInt64 = oldCycle >= oldMonthly ? (oldCycle - oldMonthly) : 0
            newMonthly = targetBytes >= preMonthCycle ? (targetBytes - preMonthCycle) : 0
        }

        rec.usedBytes = targetBytes
        rec.monthlyUsedBytes = newMonthly
        rec.dailyUsedBytes = min(rec.dailyUsedBytes ?? 0, newMonthly)
    }

    public func calibrateUsage(
        for card: SimCardOption,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        usedGB: Double,
        currentOnlineRawBytes: UInt64? = nil,
        isCurrentlyActiveCard: Bool = false,
        now: Date = Date()
    ) {
        let clampedUsed = Self.sanitizeGB(usedGB)
        let targetBytes = UInt64(clampedUsed * SimTrafficSummary.bytesPerGiB)
        let key = storageKeyForOption(card, scheme: scheme)
        let fallbackKey = effectiveFallbackSlotKey(for: card, scheme: scheme)
        let hasLiveAnchor = isCurrentlyActiveCard && currentOnlineRawBytes != nil
        let todayStart = dayStart(for: now)

        if var rec = state.records[key] {
            settlePeriodRollovers(&rec, now: now)
            applyCalibratedTargetBytes(targetBytes, to: &rec, now: now)
            rec.gapCycleKey = nil
            rec.lastGapAt = nil
            rec.lastRawTime = nil
            rec.firstDropSampleAt = nil
            rec.pendingDropCount = 0
            rec.pendingDropBytes = nil
            rec.pendingDropTime = nil
            if let raw = currentOnlineRawBytes, isCurrentlyActiveCard {
                rec.lastRawBytes = raw
                rec.lastSampleAt = now
                rec.lastDeviceScope = activeDeviceScope
                rec.needsReanchor = false
                rec.hasPendingQuotaEdit = nil
                rec.hasPendingUsageEdit = nil
            } else {
                rec.lastSampleAt = nil
                rec.needsReanchor = true
                if !card.isBuiltInESIM(for: scheme) && key == fallbackKey {
                    rec.hasPendingUsageEdit = true
                } else if currentLastObservedCardKey == nil {
                    rec.hasPendingUsageEdit = true
                }
            }
            state.records[key] = rec
        } else {
            let cycleStart = billingCycleStart(for: now, resetDay: 1)
            let raw = isCurrentlyActiveCard ? (currentOnlineRawBytes ?? 0) : 0
            state.records[key] = CardRecord(
                cardKey: key,
                simOptionRaw: card.rawValue,
                usedBytes: targetBytes,
                storedCycleKey: cycleKey(for: now, resetDay: 1),
                monthlyUsedBytes: targetBytes,
                storedMonthKey: monthKey(for: now),
                dailyUsedBytes: 0,
                storedDayKey: dayKey(for: now),
                storedDayStart: todayStart,
                lastRawBytes: raw,
                lastRawTime: nil,
                lastSampleAt: hasLiveAnchor ? now : nil,
                firstDropSampleAt: nil,
                quotaGB: 0,
                resetDay: 1,
                storedCycleStart: cycleStart,
                pendingDropCount: 0,
                needsReanchor: !hasLiveAnchor,
                hasPendingUsageEdit: !hasLiveAnchor ? true : nil,
                lastDeviceScope: activeDeviceScope
            )
        }
        markStateMutated()
        persist(now: now)
    }

    /// Explicitly zeroes billing-cycle, natural-month, and natural-day counters for `card`.
    public func resetUsage(
        for card: SimCardOption,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        currentOnlineRawBytes: UInt64? = nil,
        isCurrentlyActiveCard: Bool = false,
        now: Date = Date()
    ) {
        let key = storageKeyForOption(card, scheme: scheme)
        let fallbackKey = effectiveFallbackSlotKey(for: card, scheme: scheme)
        let hasLiveAnchor = isCurrentlyActiveCard && currentOnlineRawBytes != nil
        let todayStart = dayStart(for: now)

        if var rec = state.records[key] {
            settlePeriodRollovers(&rec, now: now)
            rec.usedBytes = 0
            rec.monthlyUsedBytes = 0
            rec.dailyUsedBytes = 0
            rec.gapCycleKey = nil
            rec.lastGapAt = nil
            rec.lastRawTime = nil
            rec.firstDropSampleAt = nil
            rec.pendingDropCount = 0
            rec.pendingDropBytes = nil
            rec.pendingDropTime = nil
            if let raw = currentOnlineRawBytes, isCurrentlyActiveCard {
                rec.lastRawBytes = raw
                rec.lastSampleAt = now
                rec.lastDeviceScope = activeDeviceScope
                rec.needsReanchor = false
                rec.hasPendingQuotaEdit = nil
                rec.hasPendingUsageEdit = nil
            } else {
                rec.lastSampleAt = nil
                rec.needsReanchor = true
                if !card.isBuiltInESIM(for: scheme) && key == fallbackKey {
                    rec.hasPendingUsageEdit = true
                } else if currentLastObservedCardKey == nil {
                    rec.hasPendingUsageEdit = true
                }
            }
            state.records[key] = rec
        } else {
            let cycleStart = billingCycleStart(for: now, resetDay: 1)
            let raw = isCurrentlyActiveCard ? (currentOnlineRawBytes ?? 0) : 0
            state.records[key] = CardRecord(
                cardKey: key,
                simOptionRaw: card.rawValue,
                usedBytes: 0,
                storedCycleKey: cycleKey(for: now, resetDay: 1),
                monthlyUsedBytes: 0,
                storedMonthKey: monthKey(for: now),
                dailyUsedBytes: 0,
                storedDayKey: dayKey(for: now),
                storedDayStart: todayStart,
                lastRawBytes: raw,
                lastRawTime: nil,
                lastSampleAt: hasLiveAnchor ? now : nil,
                firstDropSampleAt: nil,
                quotaGB: 0,
                resetDay: 1,
                storedCycleStart: cycleStart,
                pendingDropCount: 0,
                needsReanchor: !hasLiveAnchor,
                hasPendingUsageEdit: !hasLiveAnchor ? true : nil,
                lastDeviceScope: activeDeviceScope
            )
        }
        markStateMutated()
        persist(now: now)
    }

    public func dismissGapWarning(
        for card: SimCardOption,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) {
        let key = storageKeyForOption(card, scheme: scheme)
        guard var rec = state.records[key] else { return }
        settlePeriodRollovers(&rec, now: now)
        guard rec.gapCycleKey != nil || rec.lastGapAt != nil else { return }
        rec.gapCycleKey = nil
        rec.lastGapAt = nil
        state.records[key] = rec
        markStateMutated()
        persist(now: now)
    }

    public func lastOfflineHint(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        preferredSim: SimCardOption? = nil,
        now: Date = Date()
    ) -> String {
        let validSlots = supportedCards.isEmpty ? SimCardOption.allCases : supportedCards
        let resolvedCard: SimCardOption? = {
            if let pref = preferredSim, validSlots.contains(pref), hasRecord(for: pref, scheme: scheme) {
                return pref
            }
            if let last = recordedLastActiveSim, validSlots.contains(last), hasRecord(for: last, scheme: scheme) {
                return last
            }
            return validSlots.first(where: { hasRecord(for: $0, scheme: scheme) })
        }()
        guard let target = resolvedCard else { return "" }
        let sum = summary(for: target, scheme: scheme, liveDeviceRawBytes: nil, now: now)
        return String(format: "上次本地记录：%@ %.2f GB（%@）", sum.cycleUsedLabel, sum.usedGB, target.shortTitle(for: scheme))
    }

    /// Sums per-card billing-cycle `usedBytes` across deduplicated supported SIM records.
    public func totalCurrentCycleUsedBytes(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) -> UInt64 {
        let slots = supportedCards.isEmpty ? SimCardOption.allCases : supportedCards
        let activeKeys = Set(slots.map { storageKeyForOption($0, scheme: scheme) })
        var total: UInt64 = 0
        for key in activeKeys {
            guard let rec = state.records[key] else { continue }
            let resolved = cachedResolveCounters(for: key, record: rec, now: now)
            total = Self.saturatingAdd(total, resolved.cycleBytes)
        }
        return total
    }

    public func totalCurrentCycleUsedGB(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) -> Double {
        Double(totalCurrentCycleUsedBytes(supportedCards: supportedCards, scheme: scheme, now: now)) / SimTrafficSummary.bytesPerGiB
    }

    /// Sums natural calendar-month (`1st 00:00`) `monthlyUsedBytes` across deduplicated supported SIM records (`本月合计`).
    public func totalCurrentMonthUsedBytes(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) -> UInt64 {
        let slots = supportedCards.isEmpty ? SimCardOption.allCases : supportedCards
        let activeKeys = Set(slots.map { storageKeyForOption($0, scheme: scheme) })
        var total: UInt64 = 0
        for key in activeKeys {
            guard let rec = state.records[key] else { continue }
            let resolved = cachedResolveCounters(for: key, record: rec, now: now)
            total = Self.saturatingAdd(total, resolved.monthBytes)
        }
        return total
    }

    public func totalCurrentMonthUsedGB(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) -> Double {
        Double(totalCurrentMonthUsedBytes(supportedCards: supportedCards, scheme: scheme, now: now)) / SimTrafficSummary.bytesPerGiB
    }

    /// Sums natural calendar-day (`00:00`) `dailyUsedBytes` across deduplicated supported SIM records (`今日合计`).
    public func totalTodayUsedBytes(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) -> UInt64 {
        let slots = supportedCards.isEmpty ? SimCardOption.allCases : supportedCards
        let activeKeys = Set(slots.map { storageKeyForOption($0, scheme: scheme) })
        var total: UInt64 = 0
        for key in activeKeys {
            guard let rec = state.records[key] else { continue }
            let resolved = cachedResolveCounters(for: key, record: rec, now: now)
            total = Self.saturatingAdd(total, resolved.dayBytes)
        }
        return total
    }

    public func totalTodayUsedGB(
        supportedCards: [SimCardOption] = SimCardOption.allCases,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        now: Date = Date()
    ) -> Double {
        Double(totalTodayUsedBytes(supportedCards: supportedCards, scheme: scheme, now: now)) / SimTrafficSummary.bytesPerGiB
    }
}
