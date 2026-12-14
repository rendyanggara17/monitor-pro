//
//  DisplayController.swift
//  MonitorPro
//
//  Single place that turns persisted settings into actual hardware/gamma
//  changes. Used by both the menu bar app and the CLI.
//

import Foundation

struct ApplyResult {
  var hardwareMethod: BrightnessMethod
  var gammaApplied: Bool

  var summary: String {
    switch (hardwareMethod, gammaApplied) {
    case (.none, false): return "no change"
    case (.none, true): return "gamma (software)"
    case (.ddc, false): return "DDC hardware"
    case (.ddc, true): return "DDC hardware + gamma"
    case (.apple, false): return "Apple hardware"
    case (.apple, true): return "Apple hardware + gamma"
    }
  }
}

enum DisplayController {
  /// Returns stored settings, or creates defaults that preserve the display's
  /// current hardware brightness instead of blasting it to 100%.
  static func preparedSettings(for display: DisplayInfo) -> DisplaySettings {
    let store = SettingsStore.shared
    if store.hasSettings(for: display) {
      return store.settings(for: display)
    }

    var settings = DisplaySettings()
    let method = HardwareBrightness.shared.method(for: display)
    if method != .none, let current = HardwareBrightness.shared.currentPercent(display) {
      settings.brightness = mpClamp(current / 100, 0.05, 1)
      settings.useHardwareBrightness = true
    } else {
      settings.useHardwareBrightness = false
    }
    store.set(settings, for: display)
    return settings
  }

  @discardableResult
  static func apply(_ display: DisplayInfo,
                    settings: DisplaySettings? = nil,
                    restoreIfNeutral: Bool = true) -> ApplyResult {
    let settings = settings ?? preparedSettings(for: display)

    let hardware: BrightnessMethod = settings.useHardwareBrightness
      ? HardwareBrightness.shared.method(for: display)
      : .none
    if hardware != .none {
      HardwareBrightness.shared.set(display, percent: settings.brightness * 100)
    }

    let night = settings.nightEnabled
    let warmthLayer = night && settings.nightWarmthEnabled
    let dimLayer = night && settings.nightDimEnabled
    let gammaDim = (hardware == .none ? settings.brightness : 1.0)
      * (dimLayer ? settings.nightDim : 1.0)
    let kelvin = warmthLayer ? settings.nightKelvin : 6500
    let intensity = warmthLayer ? settings.nightIntensity : 0

    var gammaApplied = false
    let neutral = gammaDim >= 0.999 && intensity <= 0.001
    if neutral {
      if restoreIfNeutral {
        GammaController.shared.restore(display)
      }
    } else {
      gammaApplied = GammaController.shared.apply(display, dim: gammaDim, kelvin: kelvin, intensity: intensity)
    }

    return ApplyResult(hardwareMethod: hardware, gammaApplied: gammaApplied)
  }
}
