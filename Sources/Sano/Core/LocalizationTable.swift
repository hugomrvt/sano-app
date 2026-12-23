import Foundation

/// The two languages Sano ships. Persisted as the raw string in `UserDefaults`
/// (key `sano.language`).
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case en
    case fr

    public var id: String { rawValue }

    /// Native, self-referential display name for the toggle.
    public var displayName: String {
        switch self {
        case .en: "English"
        case .fr: "Français"
        }
    }

    /// The locale used by number / byte / temperature `FormatStyle`s so units flip
    /// alongside the strings (decimal point + MB/s + GB in EN, comma + Mo/s + Go in FR).
    public var locale: Locale {
        switch self {
        case .en: Locale(identifier: "en_US")
        case .fr: Locale(identifier: "fr_FR")
        }
    }

    public static let storageKey = "sano.language"

    public static var preferred: Self {
        if let saved = UserDefaults.standard.string(forKey: storageKey) {
            return Self(rawValue: saved) ?? .en
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("fr") == true ? .fr : .en
    }

    public func pick(_ en: String, _ fr: String) -> String { self == .fr ? fr : en }

    public subscript(_ key: LocKey) -> String {
        Self.table[self]?[key] ?? Self.table[.en]?[key] ?? key.rawValue
    }
}

/// Compile-time-checked keys for every visually load-bearing string this polish
/// pass touches. The raw value is the deck key; both the typed (`loc[.cpuCardLoad]`)
/// and string (`loc["cpu.card.load"]`) lookups resolve through the same table.
public enum LocKey: String, CaseIterable, Sendable {
    case collectingTitle   = "collecting.title"

    // CPU detail
    case cpuCollecting       = "cpu.collecting"
    case cpuCardLoad         = "cpu.card.load"
    case cpuCoresCountOne    = "cpu.cores.count.one"    // takes one %d argument
    case cpuCoresCountOther  = "cpu.cores.count.other"  // takes one %d argument
    case cpuChartWarming     = "cpu.chart.warming"
    case cpuCardSplit        = "cpu.card.split"
    case cpuSplitUser        = "cpu.split.user"
    case cpuSplitSystem      = "cpu.split.system"
    case cpuSplitNice        = "cpu.split.nice"
    case cpuSplitIdle        = "cpu.split.idle"
    case cpuCardCores        = "cpu.card.cores"
    case cpuCardFrequencyLoad = "cpu.card.freqLoad"
    case cpuFrequencyP       = "cpu.freq.p"
    case cpuFrequencyE       = "cpu.freq.e"
    case cpuFrequencyGeneric = "cpu.freq.generic"
    case cpuLoadAverage      = "cpu.loadAverage"
    case cpuUptime           = "cpu.uptime"

    // Memory detail
    case memoryCollecting       = "memory.collecting"
    case memoryCardUsed         = "memory.card.used"
    case memoryUsedOfTotal      = "memory.usedOfTotal"  // takes two %@ arguments
    case memoryCardPressure     = "memory.card.pressure"
    case memoryPressureState    = "memory.pressure.state"
    case memoryPressureNormal   = "memory.pressure.normal"
    case memoryPressureWarning  = "memory.pressure.warning"
    case memoryPressureCritical = "memory.pressure.critical"
    case memoryPressureUnknown  = "memory.pressure.unknown"
    case memoryCardBreakdown    = "memory.card.breakdown"
    case memorySegmentWired     = "memory.seg.wired"
    case memorySegmentActive    = "memory.seg.active"
    case memorySegmentInactive  = "memory.seg.inactive"
    case memorySegmentCompressed = "memory.seg.compressed"
    case memorySegmentFree      = "memory.seg.free"
    case memoryCardSwap         = "memory.card.swap"
    case memorySwapUsed         = "memory.swap.used"
    case memorySwapTotal        = "memory.swap.total"

    case analyticsTitle    = "analytics.title"
    case analyticsSubtitle = "analytics.subtitle"
    case analyticsCompare  = "analytics.compare"
    case sensorsMaxTemp    = "sensors.maxTemp"
    case networkReceived   = "network.received"
    case networkSent       = "network.sent"
    case comingSoon        = "comingSoon"

    // Module display names (placeholder / coming-soon pane)
    case moduleCPU         = "module.cpu"
    case moduleGPU         = "module.gpu"
    case moduleMemory      = "module.memory"
    case moduleDisk        = "module.disk"
    case moduleNetwork     = "module.network"
    case moduleSensors     = "module.sensors"
    case moduleBattery     = "module.battery"
    case moduleProcess     = "module.process"
    case modulePower       = "module.power"
    case moduleSystem      = "module.system"
    case comingSoonDetail  = "comingSoon.detail"   // takes one %@ argument (module name)

    // Sidebar section labels (new modules)
    case sidebarPower      = "sidebar.power"        // "Power" / "Alimentation"
    case sidebarSystem     = "sidebar.system"       // "System" / "Système"

    // ---- Système pane: static system info + thermal pressure ----
    case systemTitle           = "system.title"
    case systemSubtitle        = "system.subtitle"
    case systemInfoHeader      = "system.info.header"
    case systemModel           = "system.model"            // model identifier (hw.model)
    case systemMarketingName   = "system.marketingName"    // resolved marketing name
    case systemChip            = "system.chip"             // SoC / brand string
    case systemCores           = "system.cores"            // total logical cores
    case systemCoresPECount    = "system.cores.peCount"    // "%1$d P · %2$d E"
    case systemPerformanceCores = "system.cores.performance" // "Performance"
    case systemEfficiencyCores  = "system.cores.efficiency"  // "Efficiency"
    case systemMemory          = "system.memory"           // total RAM
    case systemOS              = "system.os"               // macOS version
    case systemOSBuild         = "system.os.build"         // build number
    case systemKernel          = "system.kernel"           // uname
    case systemUptime          = "system.uptime"           // uptime / boot time
    case systemHostname        = "system.hostname"
    case systemUptimeFormat    = "system.uptime.format"    // "%1$dd %2$dh %3$dm"
    case systemEmptyTitle      = "system.empty.title"
    case systemEmptyBody       = "system.empty.body"

    // Thermal pressure (ProcessInfo.thermalState)
    case thermalPressureHeader   = "thermal.pressure.header"
    case thermalPressureLabel    = "thermal.pressure.label"
    case thermalNominal          = "thermal.nominal"
    case thermalFair             = "thermal.fair"
    case thermalSerious          = "thermal.serious"
    case thermalCritical         = "thermal.critical"
    case thermalUnknown          = "thermal.unknown"

    // ---- Alimentation / Power pane ----
    case powerTitle            = "power.title"
    case powerSubtitle         = "power.subtitle"
    case powerPackageHeader    = "power.package.header"
    case powerCPUWatts         = "power.cpu.watts"
    case powerGPUWatts         = "power.gpu.watts"
    case powerANEWatts         = "power.ane.watts"
    case powerPackageTotal     = "power.package.total"
    case powerFrequencyHeader  = "power.frequency.header"
    case powerCPUFrequency     = "power.cpu.frequency"     // per-cluster CPU MHz
    case powerGPUFrequency     = "power.gpu.frequency"     // GPU MHz
    case powerClusterE         = "power.cluster.e"         // Efficiency cluster
    case powerClusterP         = "power.cluster.p"         // Performance cluster
    case powerBatteryFlowHeader = "power.batteryFlow.header"
    case powerBatteryFlow      = "power.batteryFlow"       // charge/discharge watts
    case powerEmptyTitle       = "power.empty.title"
    case powerEmptyBody        = "power.empty.body"
    case powerUnavailableTitle = "power.unavailable.title" // IOReport not available
    case powerUnavailableBody  = "power.unavailable.body"

    // ---- Expanded Sensors groups (SMC voltage / current / power) ----
    case sensorsTemperatureHeader = "sensors.temperature.header"
    case sensorsFanHeader         = "sensors.fan.header"
    case sensorsVoltageHeader     = "sensors.voltage.header"
    case sensorsCurrentHeader     = "sensors.current.header"
    case sensorsPowerHeader       = "sensors.power.header"
    case sensorsVoltageEmpty      = "sensors.voltage.empty"
    case sensorsCurrentEmpty      = "sensors.current.empty"
    case sensorsPowerEmpty        = "sensors.power.empty"

    // ---- Detailed Wi-Fi (CoreWLAN) fields for the Network pane ----
    case wifiHeader      = "wifi.header"
    case wifiSSID        = "wifi.ssid"
    case wifiBSSID       = "wifi.bssid"
    case wifiRSSI        = "wifi.rssi"           // signal strength (dBm)
    case wifiNoise       = "wifi.noise"          // noise floor (dBm)
    case wifiChannel     = "wifi.channel"
    case wifiTxRate      = "wifi.txRate"         // PHY transmit rate (Mbps)
    case wifiSecurity    = "wifi.security"
    case wifiEmptyTitle  = "wifi.empty.title"
    case wifiEmptyBody   = "wifi.empty.body"

    // ---- Connections / Connexions pane (defensive network inspection) ----
    case connectionsTitle            = "connections.title"
    case connectionsSubtitle         = "connections.subtitle"
    case connectionsRefresh          = "connections.refresh"
    // Connections table columns
    case connectionsColProcess       = "connections.col.process"
    case connectionsColProto         = "connections.col.proto"
    case connectionsColLocal         = "connections.col.local"
    case connectionsColRemote        = "connections.col.remote"
    case connectionsColState         = "connections.col.state"
    // Section headers
    case connectionsSectionActive    = "connections.section.active"
    case connectionsSectionListening = "connections.section.listening"
    case connectionsSectionRemote    = "connections.section.remote"
    case connectionsSectionTopTalkers = "connections.section.topTalkers"
    case connectionsSectionSignals   = "connections.section.signals"
    // No-root visibility note + opt-in geo toggle
    case connectionsNoRootNote       = "connections.noRootNote"
    case connectionsGeoToggle        = "connections.geoToggle"
    case connectionsGeoToggleHint    = "connections.geoToggle.hint"
    // Empty states
    case connectionsEmptyTitle       = "connections.empty.title"
    case connectionsEmptyBody        = "connections.empty.body"
    case connectionsListeningEmpty   = "connections.listening.empty"
    case connectionsRemoteEmpty      = "connections.remote.empty"
    case connectionsTopTalkersEmpty  = "connections.topTalkers.empty"
    case connectionsSignalsEmpty     = "connections.signals.empty"

    // Privacy pane
    case privacyTitle        = "privacy.title"
    case privacySubtitle     = "privacy.subtitle"
    case privacyBullet1Title = "privacy.bullet1.title"
    case privacyBullet1Body  = "privacy.bullet1.body"
    case privacyBullet2Title = "privacy.bullet2.title"
    case privacyBullet2Body  = "privacy.bullet2.body"
    case privacyBullet3Title = "privacy.bullet3.title"
    case privacyBullet3Body  = "privacy.bullet3.body"

    // Settings pane
    case settingsTitle    = "settings.title"
    case settingsSubtitle = "settings.subtitle"

    // Battery — shared labels
    case batterySource        = "battery.source"
    case batteryPower         = "battery.power"
    case batteryVoltage       = "battery.voltage"
    case batteryCurrent       = "battery.current"
    case batteryTimeRemaining = "battery.timeRemaining"
    case batteryACPower       = "battery.acPower"
    case batteryBattery       = "battery.battery"

    // Battery — Hero card
    case heroCharging               = "battery.hero.charging"            // %@ (watts)
    case heroFull                   = "battery.hero.full"
    case heroPluggedNotCharging     = "battery.hero.pluggedNotCharging"
    case heroOnBattery              = "battery.hero.onBattery"
    case heroSourceAdapterWatts     = "battery.source.adapterWatts"      // %d (watts)
    case heroSourceAdapterConnected = "battery.source.adapterConnected"
    case timeEstimating             = "battery.timeRemaining.estimating"
    case timeHoursMinutes           = "battery.timeRemaining.hoursMinutes" // %d h %d min
    case timeMinutes                = "battery.timeRemaining.minutes"      // %d min

    // Battery — Health card
    case batteryHealthTitle   = "battery.health.title"
    case batteryMaxCapacity   = "battery.maxCapacity"
    case batteryCycles        = "battery.cycles"
    case cyclesHigh           = "battery.cycles.high"
    case cyclesNormal         = "battery.cycles.normal"
    case batteryActualCapacity = "battery.actualCapacity"
    case capacityOfDesign     = "battery.capacity.ofDesign"             // %d (design mAh)

    // Battery — Thermal / Capacity / Daily cards
    case batteryTemperatureTitle  = "battery.temperature.title"
    case batteryTemperatureSensor = "battery.temperature.sensor"
    case batteryChargeCapacityTitle = "battery.chargeCapacity.title"
    case batteryDesign            = "battery.design"
    case batteryCurrentCharge     = "battery.currentCharge"
    case batteryCapacityHealth    = "battery.capacityHealth"            // %@ (percent)
    case batteryInstantStatusTitle = "battery.instantStatus.title"
    case batteryCharge            = "battery.charge"
    case batteryStatus            = "battery.status"
    case statusCharging           = "battery.status.charging"
    case batteryAdapterLabel      = "battery.adapterLabel"              // %@ (adapter name)

    // Battery — Cells card
    case batteryCellsTitle       = "battery.cells.title"
    case batteryCellsUnavailable = "battery.cells.unavailable"
    case batteryCellsImbalance   = "battery.cells.imbalance"            // %d mV, %@ quality
    case cellsQualityExcellent   = "battery.cells.quality.excellent"
    case cellsQualityGood        = "battery.cells.quality.good"
    case cellsQualityWatch       = "battery.cells.quality.watch"
    case batteryCell             = "battery.cell"                       // %d (cell index)

    // Battery — History card
    case batteryHistory             = "battery.history"
    case batteryPeriod              = "battery.period"
    case batteryMetric              = "battery.metric"
    case batteryHistoryFootnote     = "battery.history.footnote"
    case batteryClearHistory        = "battery.clearHistory"
    case batteryHistoryFillingTitle = "battery.history.fillingTitle"
    case batteryHistoryFillingBody  = "battery.history.fillingBody"
    case batteryChartHour           = "battery.chart.hour"

    // Battery — Tech details card
    case batteryTechDetailsTitle    = "battery.techDetails.title"
    case batteryChargeState         = "battery.chargeState"
    case batteryBatteryVoltage      = "battery.batteryVoltage"
    case batteryAdapterManufacturer = "battery.adapterManufacturer"
    case batteryAdapterPower        = "battery.adapterPower"
    case batteryConnectedToAC       = "battery.connectedToAC"

    // GPU pane
    case gpuSidebar          = "gpu.sidebar"
    case gpuUtilizationHeader = "gpu.utilization.header"
    case gpuUtilizationLabel = "gpu.utilization.label"
    case gpuRendererLabel    = "gpu.renderer.label"
    case gpuTilerLabel       = "gpu.tiler.label"
    case gpuMemoryHeader     = "gpu.memory.header"
    case gpuVRAMInUse        = "gpu.vram.inUse"
    case gpuVRAMAllocated    = "gpu.vram.allocated"
    case gpuTemperatureLabel = "gpu.temperature.label"
    case gpuEmptyTitle       = "gpu.empty.title"
    case gpuEmptyBody        = "gpu.empty.body"

    // Disk pane
    case diskSidebar         = "disk.sidebar"
    case diskVolumesHeader   = "disk.volumes.header"
    case diskThroughputHeader = "disk.throughput.header"
    case diskFree            = "disk.free"
    case diskUsed            = "disk.used"
    case diskTotal           = "disk.total"
    case diskRead            = "disk.read"
    case diskWrite           = "disk.write"
    case diskSmart           = "disk.smart"
    case diskSmartOK         = "disk.smart.ok"
    case diskSmartFail       = "disk.smart.fail"
    case diskEmptyTitle      = "disk.empty.title"
    case diskEmptyBody       = "disk.empty.body"

    // Process pane
    case processSidebar      = "process.sidebar"
    case processTopHeader    = "process.top.header"
    case processName         = "process.name"
    case processPID          = "process.pid"
    case processCPU          = "process.cpu"
    case processMemory       = "process.memory"
    case processIO           = "process.io"
    case processRefresh      = "process.refresh"
    case processSampling     = "process.sampling"
    case processEmptyTitle   = "process.empty.title"
    case processEmptyBody    = "process.empty.body"

    // Common
    case commonYes = "common.yes"
    case commonNo  = "common.no"

    // Alerts — sidebar + module
    case moduleAlerts        = "module.alerts"          // sidebar "Alertes" row label
    case alertsTitle         = "alerts.title"
    case alertsSubtitle      = "alerts.subtitle"

    // Alerts — rules list / editor
    case alertsRulesHeader   = "alerts.rules.header"
    case alertsRuleNew       = "alerts.rule.new"
    case alertsRuleEdit      = "alerts.rule.edit"
    case alertsRuleName      = "alerts.rule.name"
    case alertsRuleMetric    = "alerts.rule.metric"
    case alertsRuleOperator  = "alerts.rule.operator"
    case alertsRuleThreshold = "alerts.rule.threshold"
    case alertsRuleDuration  = "alerts.rule.duration"   // hysteresis (hold seconds)
    case alertsRuleCooldown  = "alerts.rule.cooldown"   // anti-noise (min seconds between fires)
    case alertsRuleEnabled   = "alerts.rule.enabled"
    case alertsRuleSave      = "alerts.rule.save"
    case alertsRuleDelete    = "alerts.rule.delete"
    case alertsRuleCancel    = "alerts.rule.cancel"
    case alertsRestoreDefaults = "alerts.restoreDefaults"
    case alertsRulesEmptyTitle = "alerts.rules.empty.title"
    case alertsRulesEmptyBody  = "alerts.rules.empty.body"
    case alertsDurationSeconds = "alerts.duration.seconds"  // %d s
    case alertsHoldFor         = "alerts.holdFor"           // "hold for" hysteresis label
    case alertsImmediate       = "alerts.immediate"         // duration 0 = fire immediately
    case alertsNoCooldown      = "alerts.noCooldown"        // cooldown 0

    // Alerts — journal
    case alertsJournalHeader   = "alerts.journal.header"
    case alertsJournalEmptyTitle = "alerts.journal.empty.title"
    case alertsJournalEmptyBody  = "alerts.journal.empty.body"
    case alertsJournalClear      = "alerts.journal.clear"
    case alertsIncidentFiredAt   = "alerts.incident.firedAt"       // %@ (formatted date)
    case alertsIncidentValue     = "alerts.incident.value"         // %@ (formatted triggering value)
    case alertsIncidentThreshold = "alerts.incident.threshold"     // %@ (formatted threshold)
    case alertsIncidentReplay    = "alerts.incident.replay"        // "Replay" / "Rejouer" action

    // Alerts — incident notification (app posts via UNUserNotificationCenter)
    case alertsNotificationTitle = "alerts.notification.title"     // %@ (rule name)
    case alertsNotificationBody  = "alerts.notification.body"      // %1$@ metric, %2$@ value

    // Alerts — captured snapshot section
    case alertsSnapshotProcesses = "alerts.snapshot.processes"
    case alertsSnapshotReadings  = "alerts.snapshot.readings"

    // Analytics — period comparison (R-CMP)
    case comparePeriodsTitle  = "compare.periods.title"
    case comparePeriodA       = "compare.periodA"
    case comparePeriodB       = "compare.periodB"
    case compareEnable        = "compare.enable"
    case compareDisable       = "compare.disable"
    case compareDelta         = "compare.delta"          // %@ (signed delta)
    case compareNoData        = "compare.noData"
    case compareSideBySide    = "compare.sideBySide"
    case compareOverlay       = "compare.overlay"

    // Analytics — incident replay (R-REPLAY)
    case replayTitle          = "replay.title"
    case replayTriggerAt      = "replay.triggerAt"       // %@ (formatted trigger time)
    case replayExit           = "replay.exit"
    case replayCapturedState  = "replay.capturedState"
    case replayWindowLoading  = "replay.window.loading"

    // ===================================================================
    // Epic 2 — advanced visualization surfaces (Overview / Thermal map /
    // Correlation / Activity / Gauge cockpit). EN primary + FR. Pane authors
    // bind to these; treat them as ground truth.
    // ===================================================================

    // ---- Overview / Vue d'ensemble pane (small-multiples home) ----
    case overviewSidebar       = "overview.sidebar"        // sidebar row label
    case overviewTitle         = "overview.title"
    case overviewSubtitle      = "overview.subtitle"
    case overviewCockpitHeader = "overview.cockpit.header"  // gauge cockpit section
    case overviewModulesHeader = "overview.modules.header"  // small-multiples grid section
    case overviewEmptyTitle    = "overview.empty.title"
    case overviewEmptyBody     = "overview.empty.body"

    // ---- Thermal map / Carte thermique ----
    case thermalMapSidebar     = "thermalMap.sidebar"      // sidebar row label
    case thermalMapTitle       = "thermalMap.title"
    case thermalMapSubtitle    = "thermalMap.subtitle"
    case thermalMapLegendHeader = "thermalMap.legend.header"
    case thermalMapLegendCool   = "thermalMap.legend.cool" // ramp low end
    case thermalMapLegendHot    = "thermalMap.legend.hot"  // ramp high end
    case thermalMapHottest      = "thermalMap.hottest"     // "hottest zone" callout
    case thermalMapEmptyTitle   = "thermalMap.empty.title"
    case thermalMapEmptyBody    = "thermalMap.empty.body"

    // Thermal zones (physical areas SMC sensors map to)
    case zoneCPU        = "thermalMap.zone.cpu"
    case zoneGPU        = "thermalMap.zone.gpu"
    case zoneBattery    = "thermalMap.zone.battery"
    case zonePalmRest   = "thermalMap.zone.palmRest"
    case zoneMemory     = "thermalMap.zone.memory"
    case zonePower      = "thermalMap.zone.power"          // PMU / charger area
    case zoneAirflow    = "thermalMap.zone.airflow"        // fans / exhaust
    case zoneOther      = "thermalMap.zone.other"

    // ---- Correlation heatmap (Analytics tab addition) ----
    case correlationTitle      = "correlation.title"
    case correlationSubtitle   = "correlation.subtitle"
    case correlationWindow     = "correlation.window"      // history window picker label
    case correlationLegendNeg  = "correlation.legend.neg"  // -1
    case correlationLegendZero = "correlation.legend.zero" // 0
    case correlationLegendPos  = "correlation.legend.pos"  // +1
    case correlationCell       = "correlation.cell"        // %1$@ vs %2$@ : %3$@ (r)
    case correlationEmptyTitle = "correlation.empty.title"
    case correlationEmptyBody  = "correlation.empty.body"

    // ---- Activity heatmap (time-of-day × day, Analytics tab addition) ----
    case activityTitle         = "activity.title"
    case activitySubtitle      = "activity.subtitle"
    case activityMetric        = "activity.metric"         // metric picker label
    case activityLegendLow     = "activity.legend.low"
    case activityLegendHigh    = "activity.legend.high"
    case activityEmptyTitle    = "activity.empty.title"
    case activityEmptyBody     = "activity.empty.body"

    // ---- Gauge cockpit labels (shared by Overview + standalone) ----
    case cockpitCPU            = "cockpit.cpu"             // CPU load
    case cockpitGPU            = "cockpit.gpu"             // GPU util
    case cockpitTemp           = "cockpit.temp"            // hottest temp
    case cockpitMemory         = "cockpit.memory"          // memory pressure
    case cockpitNetwork        = "cockpit.network"         // network throughput
    case cockpitFan            = "cockpit.fan"             // fan RPM
    case cockpitEmptyTitle     = "cockpit.empty.title"
    case cockpitEmptyBody      = "cockpit.empty.body"

    // ---- Fan control pane ----
    case fanTitle              = "fan.title"
    case fanSubtitle           = "fan.subtitle"
    // Live fan readouts
    case fanReadoutHeader      = "fan.readout.header"
    case fanLabel              = "fan.label"               // "Fan %d" (index)
    case fanCurrentRPM         = "fan.currentRPM"
    case fanTargetRPM          = "fan.targetRPM"
    case fanDesiredRPM         = "fan.desiredRPM"          // engine-wanted target overlay
    case fanMinRPM             = "fan.minRPM"
    case fanMaxRPM             = "fan.maxRPM"
    case fanSafeRPM            = "fan.safeRPM"
    case fanRPMUnit            = "fan.rpm.unit"            // "%d RPM"
    case fanEmptyTitle         = "fan.empty.title"
    case fanEmptyBody          = "fan.empty.body"
    // Fan modes
    case fanModeAuto           = "fan.mode.auto"
    case fanModeManual         = "fan.mode.manual"
    case fanModeCurve          = "fan.mode.curve"
    // Cooling-rule editor
    case fanRulesHeader        = "fan.rules.header"
    case fanRuleName           = "fan.rule.name"
    case fanRuleMetric         = "fan.rule.metric"
    case fanRuleSensorKey      = "fan.rule.sensorKey"
    case fanRuleThreshold      = "fan.rule.threshold"
    case fanRuleTargetPercent  = "fan.rule.targetPercent"
    case fanRuleTargetRPM      = "fan.rule.targetRPM"
    case fanRuleHysteresis     = "fan.rule.hysteresis"
    case fanRuleEnabled        = "fan.rule.enabled"
    case fanRuleAdd            = "fan.rule.add"
    case fanRuleDelete         = "fan.rule.delete"
    case fanRulesRestore       = "fan.rules.restoreDefaults"
    case fanRulesEmpty         = "fan.rules.empty"
    // On-demand cooling
    case fanBoostHeader        = "fan.boost.header"
    case fanMaxCool            = "fan.maxCool"             // the on-demand cool button
    case fanBoost              = "fan.boost"
    case fanClearOverride      = "fan.clearOverride"
    // Requires-signed-build banner
    case fanUnavailableTitle   = "fan.unavailable.title"
    case fanUnavailableBody    = "fan.unavailable.body"
    // Thermal / warranty WARNING (must be acknowledged before manual control)
    case fanWarningTitle       = "fan.warning.title"
    case fanWarningBody        = "fan.warning.body"
    case fanWarningAcknowledge = "fan.warning.acknowledge"
    case fanWarningAcknowledged = "fan.warning.acknowledged"

    // ---- Self-usage / Performance card (R-PERF, transparency + < 1.5 % CPU budget) ----
    case selfPerfHeader        = "self.perf.header"        // "Sano's own footprint"
    case selfPerfSubtitle      = "self.perf.subtitle"      // one-line transparency framing
    case selfPerfCPU           = "self.perf.cpu"           // "CPU"
    case selfPerfMemory        = "self.perf.memory"        // "Memory"
    case selfPerfEnergy        = "self.perf.energy"        // "Energy"
    case selfPerfBudget        = "self.perf.budget"        // "%@ of a 1.5 % CPU budget" — %@ = formatted cpu%
    case selfPerfBudgetLabel   = "self.perf.budget.label"  // "CPU budget"
    case selfPerfWithinBudget  = "self.perf.withinBudget"  // status pill — within budget
    case selfPerfOverBudget    = "self.perf.overBudget"    // status pill — over budget
    case selfPerfTransparency  = "self.perf.transparency"  // the "< 1.5 % CPU" transparency copy
    case selfPerfEmptyTitle    = "self.perf.empty.title"
    case selfPerfEmptyBody     = "self.perf.empty.body"

    // ---- Background network watcher settings (the only background-running piece) ----
    case networkWatchTitle          = "networkWatch.title"
    case networkWatchToggle         = "networkWatch.toggle"
    case networkWatchInterval       = "networkWatch.interval"
    case networkWatchIntervalUnit   = "networkWatch.interval.unit"   // "%d s"
    case networkWatchNote           = "networkWatch.note"            // cheap + local, no egress

    // ---- Network alert rules editor (extends the Alerts pane) ----
    case alertsNetworkRulesHeader   = "alerts.networkRules.header"
    case networkRuleKindNewListener = "networkRule.kind.newListener"
    case networkRuleKindNewOutbound = "networkRule.kind.newOutboundPublic"
    case networkRuleEnabled         = "networkRule.enabled"
    case networkRuleAllowlist       = "networkRule.allowlist"        // known hosts/IPs to ignore
    case networkRuleAllowlistHint   = "networkRule.allowlist.hint"
    case networkRuleCooldown        = "networkRule.cooldown"
    case networkRulesRestore        = "networkRule.restoreDefaults"
    case networkRulesEmpty          = "alerts.networkRules.empty"

    // ---- Network incident copy (journal + notification) ----
    case networkIncidentNewListener = "networkIncident.newListener"  // "New listener"
    case networkIncidentNewOutbound = "networkIncident.newOutbound"  // "Outbound to new host"
    case networkIncidentProcess     = "networkIncident.process"
    case networkIncidentLocal       = "networkIncident.local"
    case networkIncidentRemote      = "networkIncident.remote"
    case networkIncidentHost        = "networkIncident.host"         // reverse-DNS of the endpoint
    case networkNotifyListenerTitle = "networkIncident.notify.listener.title"
    case networkNotifyListenerBody  = "networkIncident.notify.listener.body"  // %1$@ process, %2$@ port
    case networkNotifyOutboundTitle = "networkIncident.notify.outbound.title"
    case networkNotifyOutboundBody  = "networkIncident.notify.outbound.body"  // %1$@ process, %2$@ host

    // ---- Appearance setting (R-THEME) ----
    case appearanceTitle   = "appearance.title"
    case appearanceSystem  = "appearance.system"
    case appearanceLight   = "appearance.light"
    case appearanceDark    = "appearance.dark"

    // ---- Global hotkeys setting (R-HOTKEY) ----
    case hotkeyTitle          = "hotkey.title"
    case hotkeyOpenDashboard  = "hotkey.openDashboard"
    case hotkeyEnabled        = "hotkey.enabled"
    case hotkeyShortcut       = "hotkey.shortcut"
    case hotkeyNote           = "hotkey.note"

    // ---- Bluetooth accessory battery section (R-BT) ----
    case btBatteryHeader   = "bt.battery.header"
    case btBatteryEmpty    = "bt.battery.empty"
    case btBatteryLeft     = "bt.battery.left"
    case btBatteryRight    = "bt.battery.right"
    case btBatteryCase     = "bt.battery.case"

    // ---- Parquet export label (R-PARQUET) ----
    case exportParquet     = "export.parquet"

    // ---- Software updates (in-app, Sparkle-free, opt-in network egress) ----
    case updatesTitle        = "updates.title"
    case updatesSubtitle     = "updates.subtitle"
    case updatesEnable       = "updates.enable"          // master opt-in toggle
    case updatesAutoCheck    = "updates.autoCheck"
    case updatesFeedURL      = "updates.feedURL"
    case updatesFeedURLHint  = "updates.feedURL.hint"
    case updatesCheckNow     = "updates.checkNow"
    case updatesChecking     = "updates.checking"
    case updatesUpToDate     = "updates.upToDate"
    case updatesAvailable    = "updates.available"       // takes one %@ (shortVersion)
    case updatesDownload     = "updates.download"
    case updatesFailed       = "updates.failed"          // takes one %@ (reason)
    case updatesReleaseNotes = "updates.releaseNotes"
    case updatesLastChecked  = "updates.lastChecked"     // takes one %@ (formatted date)
    case updatesNeverChecked = "updates.neverChecked"
    case updatesPrivacyNote  = "updates.privacyNote"     // opt-in / only network egress
}

extension AppLanguage {
    static let table: [AppLanguage: [LocKey: String]] = [
        .en: [
            .collectingTitle:          "Collecting…",
            .cpuCollecting:            "Sano is collecting the first processor readings. Live values appear within the first second.",
            .cpuCardLoad:              "Processor load",
            .cpuCoresCountOne:         "%d logical core",
            .cpuCoresCountOther:       "%d logical cores",
            .cpuChartWarming:          "Building chart…",
            .cpuCardSplit:             "Load distribution",
            .cpuSplitUser:             "User",
            .cpuSplitSystem:           "System",
            .cpuSplitNice:             "Nice",
            .cpuSplitIdle:             "Idle",
            .cpuCardCores:             "Cores",
            .cpuCardFrequencyLoad:     "Frequency & load",
            .cpuFrequencyP:            "P-cluster frequency",
            .cpuFrequencyE:            "E-cluster frequency",
            .cpuFrequencyGeneric:      "Frequency",
            .cpuLoadAverage:           "Load average (1 / 5 / 15 min)",
            .cpuUptime:                "Uptime",

            .memoryCollecting:         "Sano is collecting the first memory readings. Live values appear within the first second.",
            .memoryCardUsed:           "Memory used",
            .memoryUsedOfTotal:        "of %@ · %@",
            .memoryCardPressure:       "Memory pressure",
            .memoryPressureState:      "State",
            .memoryPressureNormal:     "Normal",
            .memoryPressureWarning:    "Warning",
            .memoryPressureCritical:   "Critical",
            .memoryPressureUnknown:    "Unknown",
            .memoryCardBreakdown:      "Breakdown",
            .memorySegmentWired:       "Wired",
            .memorySegmentActive:      "Active",
            .memorySegmentInactive:    "Inactive",
            .memorySegmentCompressed:  "Compressed",
            .memorySegmentFree:        "Free",
            .memoryCardSwap:           "Swap",
            .memorySwapUsed:           "Swap used",
            .memorySwapTotal:          "Swap total",

            .analyticsTitle:    "Thermal correlation",
            .analyticsSubtitle: "Overlay several metrics on one shared timeline.",
            .analyticsCompare:  "Compare periods",
            .sensorsMaxTemp:    "Peak temperature",
            .networkReceived:   "Received",
            .networkSent:       "Sent",
            .comingSoon:        "Coming soon",

            .moduleCPU:         "Processor",
            .moduleGPU:         "Graphics",
            .moduleMemory:      "Memory",
            .moduleDisk:        "Disks",
            .moduleNetwork:     "Network",
            .moduleSensors:     "Sensors",
            .moduleBattery:     "Battery",
            .moduleProcess:     "Processes",
            .modulePower:       "Power",
            .moduleSystem:      "System",
            .comingSoonDetail:  "The %@ module is coming in a future release.",

            .sidebarPower:      "Power",
            .sidebarSystem:     "System",

            .systemTitle:            "System",
            .systemSubtitle:         "Your Mac's hardware and software at a glance.",
            .systemInfoHeader:       "System information",
            .systemModel:            "Model",
            .systemMarketingName:    "Name",
            .systemChip:             "Chip",
            .systemCores:            "Cores",
            .systemCoresPECount:     "%1$d P · %2$d E",
            .systemPerformanceCores: "Performance",
            .systemEfficiencyCores:  "Efficiency",
            .systemMemory:           "Memory",
            .systemOS:               "macOS",
            .systemOSBuild:          "Build",
            .systemKernel:           "Kernel",
            .systemUptime:           "Uptime",
            .systemHostname:         "Host name",
            .systemUptimeFormat:     "%1$dd %2$dh %3$dm",
            .systemEmptyTitle:       "Reading system information",
            .systemEmptyBody:        "Sano is gathering your Mac's hardware and software details.",

            .thermalPressureHeader:  "Thermal pressure",
            .thermalPressureLabel:   "State",
            .thermalNominal:         "Nominal",
            .thermalFair:            "Fair",
            .thermalSerious:         "Serious",
            .thermalCritical:        "Critical",
            .thermalUnknown:         "Unknown",

            .powerTitle:             "Power",
            .powerSubtitle:          "Package power draw and clock frequencies.",
            .powerPackageHeader:     "Package power",
            .powerCPUWatts:          "CPU",
            .powerGPUWatts:          "GPU",
            .powerANEWatts:          "Neural Engine",
            .powerPackageTotal:      "Total package",
            .powerFrequencyHeader:   "Frequency",
            .powerCPUFrequency:      "CPU clusters",
            .powerGPUFrequency:      "GPU",
            .powerClusterE:          "Efficiency",
            .powerClusterP:          "Performance",
            .powerBatteryFlowHeader: "Battery power flow",
            .powerBatteryFlow:       "Flow",
            .powerEmptyTitle:        "Waiting for power data",
            .powerEmptyBody:         "Sano is reading package power and clock frequencies. Live watts will appear in a moment.",
            .powerUnavailableTitle:  "Power telemetry unavailable",
            .powerUnavailableBody:   "Per-package power and frequency readings aren't available on this macOS version. The rest of the dashboard is unaffected.",

            .sensorsTemperatureHeader: "Temperatures",
            .sensorsFanHeader:         "Fans",
            .sensorsVoltageHeader:     "Voltages",
            .sensorsCurrentHeader:     "Currents",
            .sensorsPowerHeader:       "Power rails",
            .sensorsVoltageEmpty:      "No voltage sensors reported.",
            .sensorsCurrentEmpty:      "No current sensors reported.",
            .sensorsPowerEmpty:        "No power-rail sensors reported.",

            .wifiHeader:      "Wi-Fi",
            .wifiSSID:        "Network",
            .wifiBSSID:       "BSSID",
            .wifiRSSI:        "Signal",
            .wifiNoise:       "Noise",
            .wifiChannel:     "Channel",
            .wifiTxRate:      "Tx rate",
            .wifiSecurity:    "Security",
            .wifiEmptyTitle:  "No Wi-Fi connection",
            .wifiEmptyBody:   "Connect to a Wi-Fi network to see signal strength, channel, and link rate.",

            .privacyTitle:        "Privacy",
            .privacySubtitle:     "Your data stays on your Mac",
            .privacyBullet1Title: "Everything stays local",
            .privacyBullet1Body:  "Sano measures your Mac on the device itself. The sensors (IOKit, SMC) are read locally and are never transmitted.",
            .privacyBullet2Title: "History never leaves your Mac",
            .privacyBullet2Body:  "Measurements are stored in a local SQLite database. No usage data is sent to any server.",
            .privacyBullet3Title: "No outbound connection by default",
            .privacyBullet3Body:  "The only possible network request — resolving your public IP address — is disabled by default and only happens if you enable it.",

            .settingsTitle:    "Settings",
            .settingsSubtitle: "Menu bar and visible modules",

            .batterySource:        "Source",
            .batteryPower:         "Power",
            .batteryVoltage:       "Voltage",
            .batteryCurrent:       "Current",
            .batteryTimeRemaining: "Time remaining",
            .batteryACPower:       "AC power",
            .batteryBattery:       "Battery",

            .heroCharging:               "Charging — %@ W",
            .heroFull:                   "Battery full",
            .heroPluggedNotCharging:     "Running on AC power",
            .heroOnBattery:              "Running on battery",
            .heroSourceAdapterWatts:     " · adapter %d W",
            .heroSourceAdapterConnected: " (adapter connected)",
            .timeEstimating:             "estimating…",
            .timeHoursMinutes:           "%d h %d min",
            .timeMinutes:                "%d min",

            .batteryHealthTitle:    "Battery health",
            .batteryMaxCapacity:    "Maximum capacity",
            .batteryCycles:         "Cycles",
            .cyclesHigh:            "high",
            .cyclesNormal:          "normal",
            .batteryActualCapacity: "Actual capacity",
            .capacityOfDesign:      "of %d design",

            .batteryTemperatureTitle:    "Temperature",
            .batteryTemperatureSensor:   "SMC sensor TB0T",
            .batteryChargeCapacityTitle: "Charge capacity",
            .batteryDesign:              "Design",
            .batteryCurrentCharge:       "Current charge",
            .batteryCapacityHealth:      "Capacity health: %@%%",
            .batteryInstantStatusTitle:  "Instant status",
            .batteryCharge:              "Charge",
            .batteryStatus:              "Status",
            .statusCharging:             "Charging",
            .batteryAdapterLabel:        "Adapter: %@",

            .batteryCellsTitle:       "Cells (balancing)",
            .batteryCellsUnavailable: "Cell data unavailable",
            .batteryCellsImbalance:   "Balance gap: %d mV %@",
            .cellsQualityExcellent:   "(excellent)",
            .cellsQualityGood:        "(good)",
            .cellsQualityWatch:       "(watch)",
            .batteryCell:             "Cell %d",

            .batteryHistory:             "History",
            .batteryPeriod:              "Period",
            .batteryMetric:              "Metric",
            .batteryHistoryFootnote:     "One sample per minute · stored locally in Application Support",
            .batteryClearHistory:        "Clear history",
            .batteryHistoryFillingTitle: "History is filling up",
            .batteryHistoryFillingBody:  "Let Sano run for a few minutes to see the curves appear.",
            .batteryChartHour:           "Hour",

            .batteryTechDetailsTitle:    "Technical details",
            .batteryChargeState:         "Charge state",
            .batteryBatteryVoltage:      "Battery voltage",
            .batteryAdapterManufacturer: "Adapter manufacturer",
            .batteryAdapterPower:        "Adapter power",
            .batteryConnectedToAC:       "Connected to AC power",

            .gpuSidebar:           "Graphics",
            .gpuUtilizationHeader: "Utilization",
            .gpuUtilizationLabel:  "Device",
            .gpuRendererLabel:     "Renderer",
            .gpuTilerLabel:        "Tiler",
            .gpuMemoryHeader:      "VRAM",
            .gpuVRAMInUse:         "In use",
            .gpuVRAMAllocated:     "Allocated",
            .gpuTemperatureLabel:  "Temperature",
            .gpuEmptyTitle:        "Waiting for GPU data",
            .gpuEmptyBody:         "Sano is reading the graphics accelerator. Live utilization and VRAM will appear in a moment.",

            .diskSidebar:          "Disks",
            .diskVolumesHeader:    "Volumes",
            .diskThroughputHeader: "Throughput",
            .diskFree:             "Free",
            .diskUsed:             "Used",
            .diskTotal:            "Total",
            .diskRead:             "Read",
            .diskWrite:            "Write",
            .diskSmart:            "SMART status",
            .diskSmartOK:          "Verified",
            .diskSmartFail:        "Failing",
            .diskEmptyTitle:       "Waiting for disk data",
            .diskEmptyBody:        "Sano is enumerating your volumes. Capacity and read/write throughput will appear in a moment.",

            .processSidebar:       "Processes",
            .processTopHeader:     "Top processes",
            .processName:          "Process",
            .processPID:           "PID",
            .processCPU:           "CPU",
            .processMemory:        "Memory",
            .processIO:            "Disk I/O",
            .processRefresh:       "Refresh",
            .processSampling:      "Sampling…",
            .processEmptyTitle:    "Waiting for process data",
            .processEmptyBody:     "Process sampling runs only while this pane is open, to stay within the energy budget. The top processes will appear in a moment.",

            .commonYes: "Yes",
            .commonNo:  "No",

            .moduleAlerts:        "Alerts",
            .alertsTitle:         "Alerts",
            .alertsSubtitle:      "Threshold rules and the incident journal.",

            .alertsRulesHeader:   "Rules",
            .alertsRuleNew:       "New rule",
            .alertsRuleEdit:      "Edit rule",
            .alertsRuleName:      "Name",
            .alertsRuleMetric:    "Metric",
            .alertsRuleOperator:  "Condition",
            .alertsRuleThreshold: "Threshold",
            .alertsRuleDuration:  "Hold for",
            .alertsRuleCooldown:  "Cooldown",
            .alertsRuleEnabled:   "Enabled",
            .alertsRuleSave:      "Save",
            .alertsRuleDelete:    "Delete",
            .alertsRuleCancel:    "Cancel",
            .alertsRestoreDefaults: "Restore defaults",
            .alertsRulesEmptyTitle: "No rules yet",
            .alertsRulesEmptyBody:  "Add a threshold rule to be alerted when a metric crosses it.",
            .alertsDurationSeconds: "%d s",
            .alertsHoldFor:         "Hold for",
            .alertsImmediate:       "Immediate",
            .alertsNoCooldown:      "None",

            .alertsJournalHeader:   "Journal",
            .alertsJournalEmptyTitle: "No incidents",
            .alertsJournalEmptyBody:  "When a rule fires, the incident appears here with a snapshot of system state.",
            .alertsJournalClear:      "Clear journal",
            .alertsIncidentFiredAt:   "Fired %@",
            .alertsIncidentValue:     "Value %@",
            .alertsIncidentThreshold: "Threshold %@",
            .alertsIncidentReplay:    "Replay",

            .alertsNotificationTitle: "Alert: %@",
            .alertsNotificationBody:  "%1$@ reached %2$@",

            .alertsSnapshotProcesses: "Top processes",
            .alertsSnapshotReadings:  "Readings",

            .comparePeriodsTitle: "Compare periods",
            .comparePeriodA:      "Period A",
            .comparePeriodB:      "Period B",
            .compareEnable:       "Compare",
            .compareDisable:      "Stop comparing",
            .compareDelta:        "Δ %@",
            .compareNoData:       "Not enough data for this period.",
            .compareSideBySide:   "Side by side",
            .compareOverlay:      "Overlay",

            .replayTitle:         "Incident replay",
            .replayTriggerAt:     "Trigger at %@",
            .replayExit:          "Exit replay",
            .replayCapturedState: "Captured state",
            .replayWindowLoading: "Loading the time window…",

            // ---- Overview ----
            .overviewSidebar:       "Overview",
            .overviewTitle:         "Overview",
            .overviewSubtitle:      "Your whole Mac at a glance — live gauges and a card per module.",
            .overviewCockpitHeader: "Cockpit",
            .overviewModulesHeader: "Modules",
            .overviewEmptyTitle:    "Composing your overview",
            .overviewEmptyBody:     "Sano is gathering the first readings. The gauges and module cards will appear in a moment.",

            // ---- Thermal map ----
            .thermalMapSidebar:     "Thermal map",
            .thermalMapTitle:       "Thermal map",
            .thermalMapSubtitle:    "Where the heat is — SMC sensors placed on your Mac and coloured by temperature.",
            .thermalMapLegendHeader: "Scale",
            .thermalMapLegendCool:  "Cool",
            .thermalMapLegendHot:   "Hot",
            .thermalMapHottest:     "Hottest zone",
            .thermalMapEmptyTitle:  "Reading temperature sensors",
            .thermalMapEmptyBody:   "Sano is mapping the SMC sensors to physical zones. The heat map will appear in a moment.",

            .zoneCPU:       "CPU",
            .zoneGPU:       "GPU",
            .zoneBattery:   "Battery",
            .zonePalmRest:  "Palm rest",
            .zoneMemory:    "Memory",
            .zonePower:     "Power",
            .zoneAirflow:   "Airflow",
            .zoneOther:     "Other",

            // ---- Correlation heatmap ----
            .correlationTitle:      "Correlation",
            .correlationSubtitle:   "How strongly each pair of metrics moves together over the selected window.",
            .correlationWindow:     "Window",
            .correlationLegendNeg:  "−1",
            .correlationLegendZero: "0",
            .correlationLegendPos:  "+1",
            .correlationCell:       "%1$@ vs %2$@: %3$@",
            .correlationEmptyTitle: "Not enough history",
            .correlationEmptyBody:  "Let Sano run for a few minutes so it can compute correlations across the window.",

            // ---- Activity heatmap ----
            .activityTitle:         "Activity",
            .activitySubtitle:      "Intensity by time of day across recent days.",
            .activityMetric:        "Metric",
            .activityLegendLow:     "Low",
            .activityLegendHigh:    "High",
            .activityEmptyTitle:    "Building the activity map",
            .activityEmptyBody:     "Sano needs a little history to fill the grid. Come back after it has run for a while.",

            // ---- Gauge cockpit ----
            .cockpitCPU:            "CPU",
            .cockpitGPU:            "GPU",
            .cockpitTemp:           "Temp",
            .cockpitMemory:         "Memory",
            .cockpitNetwork:        "Network",
            .cockpitFan:            "Fan",
            .cockpitEmptyTitle:     "Spinning up the gauges",
            .cockpitEmptyBody:      "Live values will appear as soon as the first readings arrive.",

            // ---- Fan control ----
            .fanTitle:              "Fan control",
            .fanSubtitle:           "Read live fan speeds and set cooling rules.",
            .fanReadoutHeader:      "Live fans",
            .fanLabel:              "Fan %d",
            .fanCurrentRPM:         "Current",
            .fanTargetRPM:          "Target",
            .fanDesiredRPM:         "Engine wants",
            .fanMinRPM:             "Min",
            .fanMaxRPM:             "Max",
            .fanSafeRPM:            "Safe min",
            .fanRPMUnit:            "%d RPM",
            .fanEmptyTitle:         "No fans detected",
            .fanEmptyBody:          "This Mac is fanless, or fan sensors are unavailable.",
            .fanModeAuto:           "Auto",
            .fanModeManual:         "Manual",
            .fanModeCurve:          "Curve",
            .fanRulesHeader:        "Cooling rules",
            .fanRuleName:           "Name",
            .fanRuleMetric:         "Metric",
            .fanRuleSensorKey:      "Sensor",
            .fanRuleThreshold:      "Threshold",
            .fanRuleTargetPercent:  "Fan target (%)",
            .fanRuleTargetRPM:      "Fan target (RPM)",
            .fanRuleHysteresis:     "Hold (s)",
            .fanRuleEnabled:        "Enabled",
            .fanRuleAdd:            "Add rule",
            .fanRuleDelete:         "Delete",
            .fanRulesRestore:       "Restore defaults",
            .fanRulesEmpty:         "No cooling rules yet. Add one to drive the fans from temperature.",
            .fanBoostHeader:        "On-demand cooling",
            .fanMaxCool:            "Max cool",
            .fanBoost:              "Boost",
            .fanClearOverride:      "Back to auto",
            .fanUnavailableTitle:   "Fan control needs a signed build",
            .fanUnavailableBody:    "Writing fan speeds requires a privileged helper that must be code-signed with an Apple Developer account. This local build can read speeds and preview cooling rules, but cannot command the fans. Speeds shown are live; rules are inert until a signed build is installed.",
            .fanWarningTitle:       "Manual fan control — read this first",
            .fanWarningBody:        "Overriding the firmware fan curve can let your Mac run hotter and may affect your warranty. Sano never commands a fan below its safe minimum, but you are responsible for the result. Only enable manual control if you understand the thermal risk.",
            .fanWarningAcknowledge: "I understand the risk",
            .fanWarningAcknowledged: "Risk acknowledged",

            // ---- Self-usage / Performance card ----
            .selfPerfHeader:       "Sano's own footprint",
            .selfPerfSubtitle:     "What Sano itself costs to run, measured live.",
            .selfPerfCPU:          "CPU",
            .selfPerfMemory:       "Memory",
            .selfPerfEnergy:       "Energy",
            .selfPerfBudget:       "%@ of a 1.5% CPU budget",
            .selfPerfBudgetLabel:  "CPU budget",
            .selfPerfWithinBudget: "Within budget",
            .selfPerfOverBudget:   "Over budget",
            .selfPerfTransparency: "Sano is built to stay under 1.5% CPU. We measure our own usage and show it here so you can hold us to it.",
            .selfPerfEmptyTitle:   "Measuring Sano itself",
            .selfPerfEmptyBody:    "Sano is reading its own CPU and memory use. Its live footprint will appear in a moment.",

            // ---- Connections / network-security pane ----
            .connectionsTitle:            "Connections",
            .connectionsSubtitle:         "See what your Mac is talking to and what is listening.",
            .connectionsRefresh:          "Refresh",
            .connectionsColProcess:       "Process",
            .connectionsColProto:         "Proto",
            .connectionsColLocal:         "Local address",
            .connectionsColRemote:        "Remote address",
            .connectionsColState:         "State",
            .connectionsSectionActive:    "Active connections",
            .connectionsSectionListening: "Listening ports",
            .connectionsSectionRemote:    "Remote endpoints",
            .connectionsSectionTopTalkers: "Top talkers",
            .connectionsSectionSignals:   "Security signals",
            .connectionsNoRootNote:       "Without elevated privileges, Sano can only see your own processes' connections. Full system-wide visibility would require a signed privileged helper.",
            .connectionsGeoToggle:        "Look up location & network owner",
            .connectionsGeoToggleHint:    "Stays on until you turn it off. Sends remote IPs to ipapi.co.",
            .connectionsEmptyTitle:       "No connections to show",
            .connectionsEmptyBody:        "Refresh to scan your Mac's active network connections.",
            .connectionsListeningEmpty:   "No listening ports detected.",
            .connectionsRemoteEmpty:      "No remote endpoints right now.",
            .connectionsTopTalkersEmpty:  "Per-process traffic is unavailable.",
            .connectionsSignalsEmpty:     "Nothing notable — your network posture looks clean.",

            // ---- Background network watcher settings ----
            .networkWatchTitle:        "Network watch",
            .networkWatchToggle:       "Watch for suspicious network changes",
            .networkWatchInterval:     "Scan interval",
            .networkWatchIntervalUnit: "%d s",
            .networkWatchNote:         "This is the only part of Sano that keeps running with the window closed, so it can warn you of suspicious network changes even when you're not looking. It's cheap and fully local — a quick scan of your Mac's own sockets every interval, with no network connection of its own.",

            // ---- Network alert rules ----
            .alertsNetworkRulesHeader:   "Network alerts",
            .networkRuleKindNewListener: "New listening port",
            .networkRuleKindNewOutbound: "Outbound to a new public host",
            .networkRuleEnabled:         "Enabled",
            .networkRuleAllowlist:       "Allowed hosts",
            .networkRuleAllowlistHint:   "Hosts or IPs to never flag, one per line.",
            .networkRuleCooldown:        "Cooldown",
            .networkRulesRestore:        "Restore defaults",
            .networkRulesEmpty:          "No network rules yet. Add one to be warned when something starts listening or connects to a new host.",

            // ---- Network incident copy ----
            .networkIncidentNewListener: "New listener",
            .networkIncidentNewOutbound: "Outbound to new host",
            .networkIncidentProcess:     "Process",
            .networkIncidentLocal:       "Local",
            .networkIncidentRemote:      "Remote",
            .networkIncidentHost:        "Host",
            .networkNotifyListenerTitle: "New listening port",
            .networkNotifyListenerBody:  "%1$@ started listening on port %2$@",
            .networkNotifyOutboundTitle: "Outbound to a new host",
            .networkNotifyOutboundBody:  "%1$@ connected to %2$@",

            // ---- Appearance ----
            .appearanceTitle:  "Appearance",
            .appearanceSystem: "System",
            .appearanceLight:  "Light",
            .appearanceDark:   "Dark",

            // ---- Global hotkeys ----
            .hotkeyTitle:         "Keyboard shortcuts",
            .hotkeyOpenDashboard: "Open dashboard",
            .hotkeyEnabled:       "Enabled",
            .hotkeyShortcut:      "Shortcut",
            .hotkeyNote:          "Global shortcuts work even when Sano isn't focused. They're off by default so nothing is grabbed until you turn one on.",

            // ---- Bluetooth accessory battery ----
            .btBatteryHeader: "Bluetooth devices",
            .btBatteryEmpty:  "No connected Bluetooth device reports a battery level.",
            .btBatteryLeft:   "Left",
            .btBatteryRight:  "Right",
            .btBatteryCase:   "Case",

            // ---- Parquet export ----
            .exportParquet:   "Export as Parquet",

            // ---- Software updates ----
            .updatesTitle:        "Updates",
            .updatesSubtitle:     "Check for new versions of Sano.",
            .updatesEnable:       "Check for updates",
            .updatesAutoCheck:    "Check automatically",
            .updatesFeedURL:      "Feed URL",
            .updatesFeedURLHint:  "The appcast (JSON) Sano fetches to learn about new releases.",
            .updatesCheckNow:     "Check now",
            .updatesChecking:     "Checking…",
            .updatesUpToDate:     "Sano is up to date.",
            .updatesAvailable:    "Version %@ is available",
            .updatesDownload:     "Download",
            .updatesFailed:       "Couldn't check for updates: %@",
            .updatesReleaseNotes: "Release notes",
            .updatesLastChecked:  "Last checked %@",
            .updatesNeverChecked: "Never checked",
            .updatesPrivacyNote:  "Off by default. When on, this is the only network connection Sano makes — it contacts the feed URL above to compare versions, and nothing else.",
        ],
        .fr: [
            .collectingTitle:          "Collecte en cours…",
            .cpuCollecting:            "Sano recueille les premières mesures du processeur. Les valeurs en direct apparaissent dès la première seconde.",
            .cpuCardLoad:              "Charge processeur",
            .cpuCoresCountOne:         "%d cœur logique",
            .cpuCoresCountOther:       "%d cœurs logiques",
            .cpuChartWarming:          "Graphique en cours…",
            .cpuCardSplit:             "Répartition de la charge",
            .cpuSplitUser:             "Utilisateur",
            .cpuSplitSystem:           "Système",
            .cpuSplitNice:             "Nice",
            .cpuSplitIdle:             "Inactif",
            .cpuCardCores:             "Cœurs",
            .cpuCardFrequencyLoad:     "Fréquence & charge",
            .cpuFrequencyP:            "Fréquence P",
            .cpuFrequencyE:            "Fréquence E",
            .cpuFrequencyGeneric:      "Fréquence",
            .cpuLoadAverage:           "Charge moyenne (1 / 5 / 15 min)",
            .cpuUptime:                "Temps d'activité",

            .memoryCollecting:         "Sano recueille les premières mesures de la mémoire. Les valeurs en direct apparaissent dès la première seconde.",
            .memoryCardUsed:           "Mémoire utilisée",
            .memoryUsedOfTotal:        "sur %@ · %@",
            .memoryCardPressure:       "Pression mémoire",
            .memoryPressureState:      "État",
            .memoryPressureNormal:     "Normale",
            .memoryPressureWarning:    "Avertissement",
            .memoryPressureCritical:   "Critique",
            .memoryPressureUnknown:    "Inconnue",
            .memoryCardBreakdown:      "Répartition",
            .memorySegmentWired:       "Connectée",
            .memorySegmentActive:      "Active",
            .memorySegmentInactive:    "Inactive",
            .memorySegmentCompressed:  "Compressée",
            .memorySegmentFree:        "Libre",
            .memoryCardSwap:           "Swap",
            .memorySwapUsed:           "Swap utilisé",
            .memorySwapTotal:          "Swap total",

            .analyticsTitle:    "Corrélation thermique",
            .analyticsSubtitle: "Superposez plusieurs métriques sur un axe temporel commun.",
            .analyticsCompare:  "Comparer les périodes",
            .sensorsMaxTemp:    "Température maximale",
            .networkReceived:   "Réception",
            .networkSent:       "Envoi",
            .comingSoon:        "À venir",

            .moduleCPU:         "Processeur",
            .moduleGPU:         "Graphiques",
            .moduleMemory:      "Mémoire",
            .moduleDisk:        "Disques",
            .moduleNetwork:     "Réseau",
            .moduleSensors:     "Capteurs",
            .moduleBattery:     "Batterie",
            .moduleProcess:     "Processus",
            .modulePower:       "Alimentation",
            .moduleSystem:      "Système",
            .comingSoonDetail:  "Le module %@ arrivera dans une prochaine version.",

            .sidebarPower:      "Alimentation",
            .sidebarSystem:     "Système",

            .systemTitle:            "Système",
            .systemSubtitle:         "Le matériel et le logiciel de votre Mac en un coup d'œil.",
            .systemInfoHeader:       "Informations système",
            .systemModel:            "Modèle",
            .systemMarketingName:    "Nom",
            .systemChip:             "Puce",
            .systemCores:            "Cœurs",
            .systemCoresPECount:     "%1$d P · %2$d E",
            .systemPerformanceCores: "Performance",
            .systemEfficiencyCores:  "Efficacité",
            .systemMemory:           "Mémoire",
            .systemOS:               "macOS",
            .systemOSBuild:          "Build",
            .systemKernel:           "Noyau",
            .systemUptime:           "Temps de fonctionnement",
            .systemHostname:         "Nom d'hôte",
            .systemUptimeFormat:     "%1$dj %2$dh %3$dm",
            .systemEmptyTitle:       "Lecture des informations système",
            .systemEmptyBody:        "Sano rassemble les détails matériels et logiciels de votre Mac.",

            .thermalPressureHeader:  "Pression thermique",
            .thermalPressureLabel:   "État",
            .thermalNominal:         "Nominal",
            .thermalFair:            "Modéré",
            .thermalSerious:         "Élevé",
            .thermalCritical:        "Critique",
            .thermalUnknown:         "Inconnu",

            .powerTitle:             "Alimentation",
            .powerSubtitle:          "Puissance consommée et fréquences d'horloge.",
            .powerPackageHeader:     "Puissance package",
            .powerCPUWatts:          "Processeur",
            .powerGPUWatts:          "Graphiques",
            .powerANEWatts:          "Neural Engine",
            .powerPackageTotal:      "Package total",
            .powerFrequencyHeader:   "Fréquence",
            .powerCPUFrequency:      "Clusters CPU",
            .powerGPUFrequency:      "GPU",
            .powerClusterE:          "Efficacité",
            .powerClusterP:          "Performance",
            .powerBatteryFlowHeader: "Flux d'énergie batterie",
            .powerBatteryFlow:       "Flux",
            .powerEmptyTitle:        "En attente des données d'alimentation",
            .powerEmptyBody:         "Sano lit la puissance du package et les fréquences d'horloge. Les watts en direct apparaîtront dans un instant.",
            .powerUnavailableTitle:  "Télémétrie d'alimentation indisponible",
            .powerUnavailableBody:   "Les mesures de puissance et de fréquence par package ne sont pas disponibles sur cette version de macOS. Le reste du tableau de bord n'est pas affecté.",

            .sensorsTemperatureHeader: "Températures",
            .sensorsFanHeader:         "Ventilateurs",
            .sensorsVoltageHeader:     "Tensions",
            .sensorsCurrentHeader:     "Courants",
            .sensorsPowerHeader:       "Rails d'alimentation",
            .sensorsVoltageEmpty:      "Aucun capteur de tension détecté.",
            .sensorsCurrentEmpty:      "Aucun capteur de courant détecté.",
            .sensorsPowerEmpty:        "Aucun capteur de rail d'alimentation détecté.",

            .wifiHeader:      "Wi-Fi",
            .wifiSSID:        "Réseau",
            .wifiBSSID:       "BSSID",
            .wifiRSSI:        "Signal",
            .wifiNoise:       "Bruit",
            .wifiChannel:     "Canal",
            .wifiTxRate:      "Débit Tx",
            .wifiSecurity:    "Sécurité",
            .wifiEmptyTitle:  "Aucune connexion Wi-Fi",
            .wifiEmptyBody:   "Connectez-vous à un réseau Wi-Fi pour voir la force du signal, le canal et le débit.",

            .privacyTitle:        "Vie privée",
            .privacySubtitle:     "Vos données restent chez vous",
            .privacyBullet1Title: "Tout reste en local",
            .privacyBullet1Body:  "Sano mesure votre Mac sur l'appareil lui-même. Les capteurs (IOKit, SMC) sont lus localement et ne sont jamais transmis.",
            .privacyBullet2Title: "L'historique ne quitte jamais la machine",
            .privacyBullet2Body:  "Les mesures sont stockées dans une base SQLite locale. Aucune donnée d'utilisation n'est envoyée vers un serveur.",
            .privacyBullet3Title: "Aucune connexion sortante par défaut",
            .privacyBullet3Body:  "La seule requête réseau possible — la résolution de votre adresse IP publique — est désactivée par défaut et n'a lieu que si vous l'activez.",

            .settingsTitle:    "Réglages",
            .settingsSubtitle: "Barre des menus et modules affichés",

            .batterySource:        "Source",
            .batteryPower:         "Puissance",
            .batteryVoltage:       "Tension",
            .batteryCurrent:       "Courant",
            .batteryTimeRemaining: "Temps restant",
            .batteryACPower:       "Secteur",
            .batteryBattery:       "Batterie",

            .heroCharging:               "Charge en cours — %@ W",
            .heroFull:                   "Batterie pleine",
            .heroPluggedNotCharging:     "Alimentée sur secteur",
            .heroOnBattery:              "Fonctionne sur batterie",
            .heroSourceAdapterWatts:     " · adaptateur %d W",
            .heroSourceAdapterConnected: " (adaptateur branché)",
            .timeEstimating:             "estimation…",
            .timeHoursMinutes:           "%d h %d min",
            .timeMinutes:                "%d min",

            .batteryHealthTitle:    "Santé de la batterie",
            .batteryMaxCapacity:    "Capacité maximale",
            .batteryCycles:         "Cycles",
            .cyclesHigh:            "élevé",
            .cyclesNormal:          "normal",
            .batteryActualCapacity: "Capacité réelle",
            .capacityOfDesign:      "sur %d design",

            .batteryTemperatureTitle:    "Température",
            .batteryTemperatureSensor:   "Capteur SMC TB0T",
            .batteryChargeCapacityTitle: "Capacité de charge",
            .batteryDesign:              "Design",
            .batteryCurrentCharge:       "Charge actuelle",
            .batteryCapacityHealth:      "Santé capacité : %@%%",
            .batteryInstantStatusTitle:  "État instantané",
            .batteryCharge:              "Charge",
            .batteryStatus:              "Statut",
            .statusCharging:             "Charge",
            .batteryAdapterLabel:        "Adaptateur : %@",

            .batteryCellsTitle:       "Cellules (équilibrage)",
            .batteryCellsUnavailable: "Données cellules indisponibles",
            .batteryCellsImbalance:   "Écart d'équilibrage : %d mV %@",
            .cellsQualityExcellent:   "(excellent)",
            .cellsQualityGood:        "(correct)",
            .cellsQualityWatch:       "(à surveiller)",
            .batteryCell:             "Cellule %d",

            .batteryHistory:             "Historique",
            .batteryPeriod:              "Période",
            .batteryMetric:              "Métrique",
            .batteryHistoryFootnote:     "Une mesure par minute · stockée localement dans Application Support",
            .batteryClearHistory:        "Effacer l'historique",
            .batteryHistoryFillingTitle: "L'historique se remplit",
            .batteryHistoryFillingBody:  "Laisse Sano tourner quelques minutes pour voir les courbes apparaître.",
            .batteryChartHour:           "Heure",

            .batteryTechDetailsTitle:    "Détails techniques",
            .batteryChargeState:         "État de charge",
            .batteryBatteryVoltage:      "Tension batterie",
            .batteryAdapterManufacturer: "Fabricant adaptateur",
            .batteryAdapterPower:        "Puissance adaptateur",
            .batteryConnectedToAC:       "Connecté au secteur",

            .gpuSidebar:           "Graphiques",
            .gpuUtilizationHeader: "Utilisation",
            .gpuUtilizationLabel:  "Périphérique",
            .gpuRendererLabel:     "Rendu",
            .gpuTilerLabel:        "Tuileur",
            .gpuMemoryHeader:      "VRAM",
            .gpuVRAMInUse:         "Utilisée",
            .gpuVRAMAllocated:     "Allouée",
            .gpuTemperatureLabel:  "Température",
            .gpuEmptyTitle:        "En attente des données GPU",
            .gpuEmptyBody:         "Sano lit l'accélérateur graphique. L'utilisation en direct et la VRAM apparaîtront dans un instant.",

            .diskSidebar:          "Disques",
            .diskVolumesHeader:    "Volumes",
            .diskThroughputHeader: "Débit",
            .diskFree:             "Libre",
            .diskUsed:             "Utilisé",
            .diskTotal:            "Total",
            .diskRead:             "Lecture",
            .diskWrite:            "Écriture",
            .diskSmart:            "État SMART",
            .diskSmartOK:          "Vérifié",
            .diskSmartFail:        "Défaillant",
            .diskEmptyTitle:       "En attente des données disque",
            .diskEmptyBody:        "Sano énumère vos volumes. La capacité et le débit en lecture/écriture apparaîtront dans un instant.",

            .processSidebar:       "Processus",
            .processTopHeader:     "Processus principaux",
            .processName:          "Processus",
            .processPID:           "PID",
            .processCPU:           "Processeur",
            .processMemory:        "Mémoire",
            .processIO:            "E/S disque",
            .processRefresh:       "Actualiser",
            .processSampling:      "Échantillonnage…",
            .processEmptyTitle:    "En attente des données de processus",
            .processEmptyBody:     "L'échantillonnage des processus ne s'exécute que lorsque ce volet est ouvert, pour rester dans le budget énergétique. Les principaux processus apparaîtront dans un instant.",

            .commonYes: "Oui",
            .commonNo:  "Non",

            .moduleAlerts:        "Alertes",
            .alertsTitle:         "Alertes",
            .alertsSubtitle:      "Règles de seuil et journal des incidents.",

            .alertsRulesHeader:   "Règles",
            .alertsRuleNew:       "Nouvelle règle",
            .alertsRuleEdit:      "Modifier la règle",
            .alertsRuleName:      "Nom",
            .alertsRuleMetric:    "Métrique",
            .alertsRuleOperator:  "Condition",
            .alertsRuleThreshold: "Seuil",
            .alertsRuleDuration:  "Maintenue pendant",
            .alertsRuleCooldown:  "Délai de répétition",
            .alertsRuleEnabled:   "Activée",
            .alertsRuleSave:      "Enregistrer",
            .alertsRuleDelete:    "Supprimer",
            .alertsRuleCancel:    "Annuler",
            .alertsRestoreDefaults: "Restaurer les règles par défaut",
            .alertsRulesEmptyTitle: "Aucune règle",
            .alertsRulesEmptyBody:  "Ajoutez une règle de seuil pour être alerté lorsqu'une métrique le franchit.",
            .alertsDurationSeconds: "%d s",
            .alertsHoldFor:         "Maintenue pendant",
            .alertsImmediate:       "Immédiat",
            .alertsNoCooldown:      "Aucun",

            .alertsJournalHeader:   "Journal",
            .alertsJournalEmptyTitle: "Aucun incident",
            .alertsJournalEmptyBody:  "Lorsqu'une règle se déclenche, l'incident apparaît ici avec un instantané de l'état système.",
            .alertsJournalClear:      "Vider le journal",
            .alertsIncidentFiredAt:   "Déclenché %@",
            .alertsIncidentValue:     "Valeur %@",
            .alertsIncidentThreshold: "Seuil %@",
            .alertsIncidentReplay:    "Rejouer",

            .alertsNotificationTitle: "Alerte : %@",
            .alertsNotificationBody:  "%1$@ a atteint %2$@",

            .alertsSnapshotProcesses: "Processus principaux",
            .alertsSnapshotReadings:  "Mesures",

            .comparePeriodsTitle: "Comparer les périodes",
            .comparePeriodA:      "Période A",
            .comparePeriodB:      "Période B",
            .compareEnable:       "Comparer",
            .compareDisable:      "Arrêter la comparaison",
            .compareDelta:        "Δ %@",
            .compareNoData:       "Données insuffisantes pour cette période.",
            .compareSideBySide:   "Côte à côte",
            .compareOverlay:      "Superposition",

            .replayTitle:         "Relecture d'incident",
            .replayTriggerAt:     "Déclenchement à %@",
            .replayExit:          "Quitter la relecture",
            .replayCapturedState: "État capturé",
            .replayWindowLoading: "Chargement de la fenêtre temporelle…",

            // ---- Vue d'ensemble ----
            .overviewSidebar:       "Vue d'ensemble",
            .overviewTitle:         "Vue d'ensemble",
            .overviewSubtitle:      "Tout votre Mac en un coup d'œil — jauges en direct et une carte par module.",
            .overviewCockpitHeader: "Cockpit",
            .overviewModulesHeader: "Modules",
            .overviewEmptyTitle:    "Composition de la vue d'ensemble",
            .overviewEmptyBody:     "Sano rassemble les premières mesures. Les jauges et les cartes de module apparaîtront dans un instant.",

            // ---- Carte thermique ----
            .thermalMapSidebar:     "Carte thermique",
            .thermalMapTitle:       "Carte thermique",
            .thermalMapSubtitle:    "Où se trouve la chaleur — capteurs SMC placés sur votre Mac et colorés par température.",
            .thermalMapLegendHeader: "Échelle",
            .thermalMapLegendCool:  "Froid",
            .thermalMapLegendHot:   "Chaud",
            .thermalMapHottest:     "Zone la plus chaude",
            .thermalMapEmptyTitle:  "Lecture des capteurs de température",
            .thermalMapEmptyBody:   "Sano associe les capteurs SMC aux zones physiques. La carte thermique apparaîtra dans un instant.",

            .zoneCPU:       "Processeur",
            .zoneGPU:       "Graphiques",
            .zoneBattery:   "Batterie",
            .zonePalmRest:  "Repose-poignets",
            .zoneMemory:    "Mémoire",
            .zonePower:     "Alimentation",
            .zoneAirflow:   "Ventilation",
            .zoneOther:     "Autre",

            // ---- Carte de corrélation ----
            .correlationTitle:      "Corrélation",
            .correlationSubtitle:   "À quel point chaque paire de métriques évolue ensemble sur la fenêtre sélectionnée.",
            .correlationWindow:     "Fenêtre",
            .correlationLegendNeg:  "−1",
            .correlationLegendZero: "0",
            .correlationLegendPos:  "+1",
            .correlationCell:       "%1$@ vs %2$@ : %3$@",
            .correlationEmptyTitle: "Historique insuffisant",
            .correlationEmptyBody:  "Laisse Sano tourner quelques minutes pour calculer les corrélations sur la fenêtre.",

            // ---- Carte d'activité ----
            .activityTitle:         "Activité",
            .activitySubtitle:      "Intensité par heure de la journée sur les jours récents.",
            .activityMetric:        "Métrique",
            .activityLegendLow:     "Faible",
            .activityLegendHigh:    "Élevé",
            .activityEmptyTitle:    "Construction de la carte d'activité",
            .activityEmptyBody:     "Sano a besoin d'un peu d'historique pour remplir la grille. Reviens après l'avoir laissé tourner un moment.",

            // ---- Cockpit de jauges ----
            .cockpitCPU:            "Processeur",
            .cockpitGPU:            "GPU",
            .cockpitTemp:           "Temp.",
            .cockpitMemory:         "Mémoire",
            .cockpitNetwork:        "Réseau",
            .cockpitFan:            "Ventilateur",
            .cockpitEmptyTitle:     "Démarrage des jauges",
            .cockpitEmptyBody:      "Les valeurs en direct apparaîtront dès l'arrivée des premières mesures.",

            // ---- Contrôle des ventilateurs ----
            .fanTitle:              "Contrôle des ventilateurs",
            .fanSubtitle:           "Lisez les vitesses en direct et définissez des règles de refroidissement.",
            .fanReadoutHeader:      "Ventilateurs en direct",
            .fanLabel:              "Ventilateur %d",
            .fanCurrentRPM:         "Actuel",
            .fanTargetRPM:          "Cible",
            .fanDesiredRPM:         "Cible du moteur",
            .fanMinRPM:             "Min",
            .fanMaxRPM:             "Max",
            .fanSafeRPM:            "Min. sûr",
            .fanRPMUnit:            "%d tr/min",
            .fanEmptyTitle:         "Aucun ventilateur détecté",
            .fanEmptyBody:          "Ce Mac est sans ventilateur, ou les capteurs sont indisponibles.",
            .fanModeAuto:           "Auto",
            .fanModeManual:         "Manuel",
            .fanModeCurve:          "Courbe",
            .fanRulesHeader:        "Règles de refroidissement",
            .fanRuleName:           "Nom",
            .fanRuleMetric:         "Métrique",
            .fanRuleSensorKey:      "Capteur",
            .fanRuleThreshold:      "Seuil",
            .fanRuleTargetPercent:  "Cible ventilateur (%)",
            .fanRuleTargetRPM:      "Cible ventilateur (tr/min)",
            .fanRuleHysteresis:     "Maintien (s)",
            .fanRuleEnabled:        "Activée",
            .fanRuleAdd:            "Ajouter une règle",
            .fanRuleDelete:         "Supprimer",
            .fanRulesRestore:       "Rétablir les valeurs par défaut",
            .fanRulesEmpty:         "Aucune règle de refroidissement. Ajoutez-en une pour piloter les ventilateurs selon la température.",
            .fanBoostHeader:        "Refroidissement à la demande",
            .fanMaxCool:            "Refroidissement max",
            .fanBoost:              "Boost",
            .fanClearOverride:      "Retour à l'auto",
            .fanUnavailableTitle:   "Le contrôle nécessite une version signée",
            .fanUnavailableBody:    "Écrire les vitesses des ventilateurs requiert un assistant privilégié qui doit être signé avec un compte Apple Developer. Cette version locale peut lire les vitesses et prévisualiser les règles, mais ne peut pas commander les ventilateurs. Les vitesses affichées sont réelles ; les règles restent inactives tant qu'une version signée n'est pas installée.",
            .fanWarningTitle:       "Contrôle manuel — à lire d'abord",
            .fanWarningBody:        "Outrepasser la courbe de ventilation du firmware peut faire chauffer davantage votre Mac et peut affecter votre garantie. Sano ne commande jamais un ventilateur sous son minimum sûr, mais vous êtes responsable du résultat. N'activez le contrôle manuel que si vous comprenez le risque thermique.",
            .fanWarningAcknowledge: "Je comprends le risque",
            .fanWarningAcknowledged: "Risque accepté",

            // ---- Empreinte / Performance de Sano ----
            .selfPerfHeader:       "Empreinte de Sano",
            .selfPerfSubtitle:     "Ce que Sano coûte lui-même à faire tourner, mesuré en direct.",
            .selfPerfCPU:          "Processeur",
            .selfPerfMemory:       "Mémoire",
            .selfPerfEnergy:       "Énergie",
            .selfPerfBudget:       "%@ d'un budget de 1,5 % CPU",
            .selfPerfBudgetLabel:  "Budget CPU",
            .selfPerfWithinBudget: "Dans le budget",
            .selfPerfOverBudget:   "Au-dessus du budget",
            .selfPerfTransparency: "Sano est conçu pour rester sous 1,5 % de CPU. Nous mesurons notre propre usage et l'affichons ici pour que vous puissiez nous y tenir.",
            .selfPerfEmptyTitle:   "Mesure de Sano lui-même",
            .selfPerfEmptyBody:    "Sano lit son propre usage CPU et mémoire. Son empreinte en direct apparaîtra dans un instant.",

            // ---- Connexions / pane sécurité réseau ----
            .connectionsTitle:            "Connexions",
            .connectionsSubtitle:         "Voyez avec qui votre Mac communique et ce qui est à l'écoute.",
            .connectionsRefresh:          "Actualiser",
            .connectionsColProcess:       "Processus",
            .connectionsColProto:         "Proto",
            .connectionsColLocal:         "Adresse locale",
            .connectionsColRemote:        "Adresse distante",
            .connectionsColState:         "État",
            .connectionsSectionActive:    "Connexions actives",
            .connectionsSectionListening: "Ports en écoute",
            .connectionsSectionRemote:    "Hôtes distants",
            .connectionsSectionTopTalkers: "Plus gros consommateurs",
            .connectionsSectionSignals:   "Signaux de sécurité",
            .connectionsNoRootNote:       "Sans privilèges élevés, Sano ne voit que les connexions de vos propres processus. Une visibilité complète sur tout le système nécessiterait un assistant privilégié signé.",
            .connectionsGeoToggle:        "Rechercher le pays et le propriétaire du réseau",
            .connectionsGeoToggleHint:    "Reste activée jusqu’à ce que vous la désactiviez. Envoie les adresses IP distantes à ipapi.co.",
            .connectionsEmptyTitle:       "Aucune connexion à afficher",
            .connectionsEmptyBody:        "Actualisez pour analyser les connexions réseau actives de votre Mac.",
            .connectionsListeningEmpty:   "Aucun port en écoute détecté.",
            .connectionsRemoteEmpty:      "Aucun hôte distant pour le moment.",
            .connectionsTopTalkersEmpty:  "Le trafic par processus est indisponible.",
            .connectionsSignalsEmpty:     "Rien à signaler — votre posture réseau semble saine.",

            // ---- Surveillance réseau en arrière-plan ----
            .networkWatchTitle:        "Surveillance réseau",
            .networkWatchToggle:       "Surveiller les changements réseau suspects",
            .networkWatchInterval:     "Intervalle d'analyse",
            .networkWatchIntervalUnit: "%d s",
            .networkWatchNote:         "C'est la seule partie de Sano qui continue de tourner fenêtre fermée, afin de vous avertir des changements réseau suspects même quand vous ne regardez pas. Elle est légère et entièrement locale — une analyse rapide des sockets de votre Mac à chaque intervalle, sans aucune connexion réseau propre.",

            // ---- Alertes réseau ----
            .alertsNetworkRulesHeader:   "Alertes réseau",
            .networkRuleKindNewListener: "Nouveau port en écoute",
            .networkRuleKindNewOutbound: "Connexion vers un nouvel hôte public",
            .networkRuleEnabled:         "Activée",
            .networkRuleAllowlist:       "Hôtes autorisés",
            .networkRuleAllowlistHint:   "Hôtes ou IP à ne jamais signaler, un par ligne.",
            .networkRuleCooldown:        "Délai de répétition",
            .networkRulesRestore:        "Rétablir les valeurs par défaut",
            .networkRulesEmpty:          "Aucune règle réseau. Ajoutez-en une pour être averti lorsqu'un programme se met à l'écoute ou se connecte à un nouvel hôte.",

            // ---- Texte des incidents réseau ----
            .networkIncidentNewListener: "Nouveau service en écoute",
            .networkIncidentNewOutbound: "Connexion vers un nouvel hôte",
            .networkIncidentProcess:     "Processus",
            .networkIncidentLocal:       "Local",
            .networkIncidentRemote:      "Distant",
            .networkIncidentHost:        "Hôte",
            .networkNotifyListenerTitle: "Nouveau port en écoute",
            .networkNotifyListenerBody:  "%1$@ s'est mis à écouter sur le port %2$@",
            .networkNotifyOutboundTitle: "Connexion vers un nouvel hôte",
            .networkNotifyOutboundBody:  "%1$@ s'est connecté à %2$@",

            // ---- Apparence ----
            .appearanceTitle:  "Apparence",
            .appearanceSystem: "Système",
            .appearanceLight:  "Clair",
            .appearanceDark:   "Sombre",

            // ---- Raccourcis clavier globaux ----
            .hotkeyTitle:         "Raccourcis clavier",
            .hotkeyOpenDashboard: "Ouvrir le tableau de bord",
            .hotkeyEnabled:       "Activé",
            .hotkeyShortcut:      "Raccourci",
            .hotkeyNote:          "Les raccourcis globaux fonctionnent même quand Sano n'a pas le focus. Ils sont désactivés par défaut : rien n'est capturé tant que vous n'en activez pas un.",

            // ---- Batterie des appareils Bluetooth ----
            .btBatteryHeader: "Appareils Bluetooth",
            .btBatteryEmpty:  "Aucun appareil Bluetooth connecté ne communique son niveau de batterie.",
            .btBatteryLeft:   "Gauche",
            .btBatteryRight:  "Droite",
            .btBatteryCase:   "Boîtier",

            // ---- Export Parquet ----
            .exportParquet:   "Exporter en Parquet",

            // ---- Mises à jour ----
            .updatesTitle:        "Mises à jour",
            .updatesSubtitle:     "Recherchez de nouvelles versions de Sano.",
            .updatesEnable:       "Rechercher les mises à jour",
            .updatesAutoCheck:    "Vérifier automatiquement",
            .updatesFeedURL:      "URL du flux",
            .updatesFeedURLHint:  "Le flux (JSON) que Sano interroge pour connaître les nouvelles versions.",
            .updatesCheckNow:     "Vérifier maintenant",
            .updatesChecking:     "Vérification…",
            .updatesUpToDate:     "Sano est à jour.",
            .updatesAvailable:    "La version %@ est disponible",
            .updatesDownload:     "Télécharger",
            .updatesFailed:       "Impossible de vérifier les mises à jour : %@",
            .updatesReleaseNotes: "Notes de version",
            .updatesLastChecked:  "Dernière vérification %@",
            .updatesNeverChecked: "Jamais vérifié",
            .updatesPrivacyNote:  "Désactivé par défaut. Une fois activé, c'est la seule connexion réseau que Sano établit — il contacte l'URL du flux ci-dessus pour comparer les versions, et rien d'autre.",
        ],
    ]
}
