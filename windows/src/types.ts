export type AppAppearance = "system" | "light" | "dark";
export type PresetAccent =
  | "indigo"
  | "blue"
  | "teal"
  | "green"
  | "orange"
  | "pink"
  | "slate";
export type MainTab = "overview" | "devices" | "sms" | "sim";
export type SignalGrade = "优秀" | "良好" | "一般" | "较差";
export type ThermalLevel = "normal" | "warm" | "hot" | "unknown";
export type ZteDeviceFamily =
  | "f50Pro"
  | "u30Pro"
  | "v50"
  | "u30"
  | "m3"
  | "f40RedCap"
  | "f50"
  | "genericZte";
export type SimSlotScheme =
  | "f50ProDualPhysicalAndEsim"
  | "v50SinglePhysicalAndEsim"
  | "dualSlot01"
  | "singlePhysical";
export type WriteSupportTier = "verified" | "unverifiedReadOnly";
export type SimCardRaw = "11" | "12" | "0" | "1" | "2";

export interface OverviewSnapshot {
  deviceTitle: string;
  networkBadge: string;
  primaryBand: string | null;
  isConnected: boolean;
  pppStatusText: string;
  carrierName: string;
  activeSim: SimCardRaw | null;
  signalBars4: number;
  downloadMbps: number | null;
  uploadMbps: number | null;
  qciSummary: string;
  cpuTempC: number | null;
  thermalLevel: ThermalLevel;
  bandSummary: string;
  qciLabel: string | null;
  compactModulationText: string | null;
  rsrp: number | null;
  rsrpGrade: SignalGrade | null;
  sinr: number | null;
  sinrGrade: SignalGrade | null;
  rsrq: number | null;
  rsrqGrade: SignalGrade | null;
  modulationSummary: string;
  pciText: string;
  deviceRawUsedBytes: number;
  hasValidDeviceRawBytes: boolean | null;
  unreadSmsCount: number;
  firmwareVersion: string;
  crVersion: string;
  hardwareVersion: string;
  modelName: string;
  isDualSimSmartSwitchOn: boolean;
  supportedCards: SimCardRaw[];
  deviceFamily: ZteDeviceFamily;
  deviceDisplayName: string;
  simSlotScheme: SimSlotScheme;
  writeSupportTier: WriteSupportTier;
  requiresAuthForRead: boolean;
  isLockedAwaitingReadPassword: boolean;
  readAuthErrorMessage: string | null;
  batteryPercent: number | null;
  isBatteryCharging: boolean;
}

export interface SimTrafficSummary {
  cardLabel: string;
  usedBytes: number;
  dailyUsedBytes: number;
  deviceCounterBytes: number;
  quotaGB: number;
  resetDay: number;
  usedGB: number;
  dailyUsedGB: number;
  deviceCounterGB: number;
  remainingGB: number;
  progressFraction: number;
  isOverQuota: boolean;
  hasPossibleGap?: boolean;
  gapNoticeText?: string | null;
}

export interface SimCardSlotDto {
  rawValue: SimCardRaw;
  shortTitle: string;
  fullTitle: string;
  isBuiltInESIM: boolean;
  cycleUsedLabel: string;
  traffic: SimTrafficSummary;
}

export interface ConnectedDevice {
  id: string;
  displayMac: string;
  wireMac: string;
  rawWireMac?: string;
  name: string;
  ip: string;
  isSelf: boolean;
}

export interface BlockedDevice {
  id: string;
  displayMac: string;
  wireMac: string;
  name: string;
}

export interface SmsItem {
  id: string;
  number: string;
  body: string;
  displayTime: string;
  rawDate: string;
  tag: number; // -1 unknown, 0 read, 1 unread, 2 sent, 3 failed, 4 draft
  otpCode: string | null;
}

export interface SmsCounterInfo {
  codeUnits: number;
  currentCap: number;
  parts: number;
  maxParts: number;
  isOverLimit: boolean;
}

export interface ReleaseDto {
  version: string;
  tagName: string;
  releaseNotes: string;
  htmlUrl: string;
  isPrerelease: boolean;
}

export interface UpdateStateDto {
  kind:
    | "idle"
    | "checking"
    | "upToDate"
    | "available"
    | "downloading"
    | "verifying"
    | "installing"
    | "failed";
  checkedVersion: string | null;
  progress: number | null;
  message: string | null;
  release: ReleaseDto | null;
}

export interface AppViewStateDto {
  appearance: AppAppearance;
  effectiveDark: boolean;
  presetAccent: PresetAccent;
  customAccentHex: string | null;
  resolvedAccentHex: string;
  gatewayIP: string;
  hasSavedPassword: boolean;
  launchAtLogin: boolean;
  needsLoginItemApproval: boolean;
  autoHideWhenDisconnected: boolean;
  autoCheckUpdates: boolean;
  includePrereleaseUpdates: boolean;
  allowUnverifiedZteWrites: boolean;
  isExportingDiagnostic: boolean;

  selectedTab: MainTab;
  isSettingsOpen: boolean;
  isOnline: boolean;
  isConnecting: boolean;
  isOnTargetNetwork: boolean;
  isInitialBootstrapPending: boolean;
  isWriteBusy: boolean;
  switchingTargetSim: SimCardRaw | null;

  snapshot: OverviewSnapshot | null;
  currentSimSlotScheme: SimSlotScheme;
  supportsSimSwitching: boolean;
  preferredQuotaSim: SimCardRaw;
  cardDetails: SimCardSlotDto[];
  activeTraffic: SimTrafficSummary;
  totalTodayTrafficUsedGB: number;
  totalTrafficUsedGB: number;
  lastOfflineTrafficHint: string;

  onlineDevices: ConnectedDevice[];
  blockedDevices: BlockedDevice[];
  aclMode: string;

  smsItems: SmsItem[];
  smsUsedCount: number;
  smsTotalCapacity: number;
  unreadSmsListCount: number;
  deletableSmsCount: number;
  oldest20DeletableCount: number;
  smsDraftRecipient: string;
  smsDraftBody: string;
  smsCounter: SmsCounterInfo;

  toastText: string | null;
  toastShowsOpenSettings: boolean;
  connectionFeedbackText: string | null;
  connectionFeedbackIsError: boolean;
  footerStatusText: string;

  appVersion: string;
  canPerformInPlaceUpdate: boolean;
  hasAvailableUpdateBadge: boolean;
  updateState: UpdateStateDto;
}
