//
//  SettingsStore.swift
//  MonitorPro
//
//  Persisted per-display settings, gamma baselines and virtual display
//  definitions. Kept in one JSON blob inside UserDefaults.
//

import Foundation

struct DisplaySettings: Codable, Equatable {
  /// 0.05 ... 1.0. Applied to hardware brightness (DDC / Apple) or gamma.
  var brightness: Double = 1.0
  /// Use real backlight control when the display supports it.
  var useHardwareBrightness: Bool = true

  var nightEnabled: Bool = false
  var nightKelvin: Double = 3400
  var nightIntensity: Double = 0.55
  /// Extra dimming used only while night mode is on (0.2 ... 1.0).
  var nightDim: Double = 0.85
  /// Independent layers: turn warmth or dim off without leaving night mode.
  var nightWarmthEnabled: Bool = true
  var nightDimEnabled: Bool = true

  init() {}

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 1.0
    useHardwareBrightness = try c.decodeIfPresent(Bool.self, forKey: .useHardwareBrightness) ?? true
    nightEnabled = try c.decodeIfPresent(Bool.self, forKey: .nightEnabled) ?? false
    nightKelvin = try c.decodeIfPresent(Double.self, forKey: .nightKelvin) ?? 3400
    nightIntensity = try c.decodeIfPresent(Double.self, forKey: .nightIntensity) ?? 0.55
    nightDim = try c.decodeIfPresent(Double.self, forKey: .nightDim) ?? 0.85
    nightWarmthEnabled = try c.decodeIfPresent(Bool.self, forKey: .nightWarmthEnabled) ?? true
    nightDimEnabled = try c.decodeIfPresent(Bool.self, forKey: .nightDimEnabled) ?? true
  }
}

struct GammaBaseline: Codable, Equatable {
  var red: [Double]
  var green: [Double]
  var blue: [Double]
  var count: Int
}

struct VirtualDisplayDefinition: Codable, Equatable {
  var name: String
  var width: Int
  var height: Int
  /// 2 = HiDPI (renders at 2× and lets macOS downscale), 1 = low-res.
  var scale: Int
  var refreshRate: Double
  var diagonalInches: Double
  var serial: UInt32
  /// prefsKey of the physical display that should mirror this virtual display.
  var mirrorTarget: String?
}

private struct StoredState: Codable {
  var settings: [String: DisplaySettings] = [:]
  var virtualDisplays: [VirtualDisplayDefinition] = []
  var gammaBaselines: [String: GammaBaseline] = [:]
}

final class SettingsStore {
  static let shared = SettingsStore()

  /// Posted through DistributedNotificationCenter after every save, so a
  /// short-lived CLI process can ask the running menu bar app to re-apply
  /// settings. Gamma tables are dropped when the process that owns them exits,
  /// so the long-lived app is what keeps night mode on screen.
  static let changedNotification = Notification.Name("local.monitorpro.settingsChanged")
  let processToken = UUID().uuidString

  private let defaults = UserDefaults(suiteName: "local.monitorpro.settings") ?? UserDefaults.standard
  private let stateKey = "state.v1"
  private var state = StoredState()
  private var saveWork: DispatchWorkItem?

  private init() {
    load()
  }

  private func load() {
    guard let data = defaults.data(forKey: stateKey) else { return }
    do {
      state = try JSONDecoder().decode(StoredState.self, from: data)
    } catch {
      NSLog("[MonitorPro] Could not decode settings: \(error)")
      state = StoredState()
    }
  }

  /// Re-read settings written by another process (a CLI invocation).
  func reload() {
    saveWork?.cancel()
    saveWork = nil
    load()
  }

  // MARK: Display settings

  func settings(for display: DisplayInfo) -> DisplaySettings {
    state.settings[display.prefsKey] ?? DisplaySettings()
  }

  func hasSettings(for display: DisplayInfo) -> Bool {
    state.settings[display.prefsKey] != nil
  }

  func settings(forKey key: String) -> DisplaySettings {
    state.settings[key] ?? DisplaySettings()
  }

  func set(_ settings: DisplaySettings, for display: DisplayInfo) {
    state.settings[display.prefsKey] = settings
    saveSoon()
  }

  func removeSettings(for display: DisplayInfo) {
    state.settings[display.prefsKey] = nil
    saveSoon()
  }

  // MARK: Gamma baselines

  func gammaBaseline(forKey key: String) -> GammaBaseline? {
    state.gammaBaselines[key]
  }

  func setGammaBaseline(_ baseline: GammaBaseline, forKey key: String) {
    state.gammaBaselines[key] = baseline
    saveSoon()
  }

  func removeGammaBaseline(forKey key: String) {
    state.gammaBaselines[key] = nil
    saveSoon()
  }

  // MARK: Virtual displays

  var virtualDisplays: [VirtualDisplayDefinition] {
    get { state.virtualDisplays }
    set { state.virtualDisplays = newValue; saveSoon() }
  }

  // MARK: Saving

  func saveSoon() {
    saveWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.saveNow() }
    saveWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
  }

  func saveNow() {
    saveWork?.cancel()
    saveWork = nil
    do {
      let data = try JSONEncoder().encode(state)
      defaults.set(data, forKey: stateKey)
      DistributedNotificationCenter.default().postNotificationName(
        SettingsStore.changedNotification,
        object: nil,
        userInfo: ["sender": processToken],
        deliverImmediately: true
      )
    } catch {
      NSLog("[MonitorPro] Could not encode settings: \(error)")
    }
  }

  /// Ask a running menu bar app to reload and re-apply, without changing
  /// settings. Used after CLI mode/mirror changes: those reset the gamma table,
  /// and gamma written by a CLI process disappears when it exits. The sender
  /// token is deliberately different from `processToken` so the app handles it.
  func requestReapply() {
    DistributedNotificationCenter.default().postNotificationName(
      SettingsStore.changedNotification,
      object: nil,
      userInfo: ["sender": "\(processToken)-reapply"],
      deliverImmediately: true
    )
  }
}
