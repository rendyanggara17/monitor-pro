//
//  Gamma.swift
//  MonitorPro
//
//  Software brightness + night warmth by scaling the display's gamma table.
//  This works on every display that exposes a CG gamma table (most real
//  monitors) and does not affect screenshots.
//
//  The untouched table is captured once and persisted per display, so the
//  CLI and the menu bar app do not compound their dimming on each other.
//

import Foundation
import AppKit
import CoreGraphics

func mpClamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
  min(max(value, lower), upper)
}

enum ColorTemperature {
  /// Tanner Helland's black-body approximation (1000K ... 10000K).
  static func channelValues(kelvin: Double) -> (Double, Double, Double) {
    let t = mpClamp(kelvin, 1000, 10000) / 100.0
    var r: Double
    var g: Double
    var b: Double

    if t <= 66 {
      r = 255
      g = 99.4708025861 * log(t) - 161.1195681661
      if t <= 19 {
        b = 0
      } else {
        b = 138.5177312231 * log(t - 10) - 305.0447927307
      }
    } else {
      r = 329.698727446 * pow(t - 60, -0.1332047592)
      g = 288.1221695283 * pow(t - 60, -0.0755148492)
      b = 255
    }
    return (mpClamp(r, 0, 255) / 255, mpClamp(g, 0, 255) / 255, mpClamp(b, 0, 255) / 255)
  }

  /// Multipliers relative to 6500K (neutral), blended by intensity.
  static func multipliers(kelvin: Double, intensity: Double) -> (Double, Double, Double) {
    let target = channelValues(kelvin: kelvin)
    let neutral = channelValues(kelvin: 6500)
    let t = mpClamp(intensity, 0, 1)

    let r = neutral.0 > 0 ? target.0 / neutral.0 : 1
    let g = neutral.1 > 0 ? target.1 / neutral.1 : 1
    let b = neutral.2 > 0 ? target.2 / neutral.2 : 1

    return (
      mpClamp(1 - t * (1 - r), 0, 1),
      mpClamp(1 - t * (1 - g), 0, 1),
      mpClamp(1 - t * (1 - b), 0, 1)
    )
  }
}

final class GammaController {
  static let shared = GammaController()

  private let store = SettingsStore.shared
  private var baselines: [String: GammaBaseline] = [:]
  private var appliedIDs: Set<CGDirectDisplayID> = []
  /// Last values written per display. Re-applying identical values is skipped:
  /// refreshAll() runs on every wake/reconfiguration and rewriting a 256-entry
  /// table each time is pure waste. Cleared on mode changes, which reset gamma.
  private var lastWrite: [CGDirectDisplayID: (dim: Double, kelvin: Double, intensity: Double)] = [:]

  // MARK: Baseline

  func baseline(for display: DisplayInfo) -> GammaBaseline? {
    let key = display.prefsKey
    if let cached = baselines[key] {
      return cached
    }
    if let stored = store.gammaBaseline(forKey: key) {
      // If the table was captured while another app was dimming it (peak well
      // below 1.0), and the current table is clean and neutral again, adopt
      // the clean one. This heals a baseline contaminated by BetterDisplay /
      // f.lux after the user quits that app.
      if let storedPeak = stored.red.max(), storedPeak < 0.95,
         let current = readTable(display),
         isCleanNeutral(current),
         let currentPeak = current.red.max(),
         currentPeak > storedPeak + 0.05 {
        NSLog("[MonitorPro] Clean gamma table found for \(display.name); baseline updated.")
        baselines[key] = current
        store.setGammaBaseline(current, forKey: key)
        store.saveNow()
        return current
      }
      baselines[key] = stored
      return stored
    }
    guard let captured = capture(display) else { return nil }
    baselines[key] = captured
    store.setGammaBaseline(captured, forKey: key)
    store.saveNow()
    return captured
  }

  private func isCleanNeutral(_ table: GammaBaseline) -> Bool {
    guard let r = table.red.max(), let g = table.green.max(), let b = table.blue.max() else {
      return false
    }
    let peaks = [r, g, b]
    guard let low = peaks.min(), let high = peaks.max() else { return false }
    return low > 0.95 && (high - low) < 0.02
  }

  func supports(_ display: DisplayInfo) -> Bool {
    baseline(for: display) != nil
  }

  private func readTable(_ display: DisplayInfo) -> GammaBaseline? {
    var red = [CGGammaValue](repeating: 0, count: 256)
    var green = [CGGammaValue](repeating: 0, count: 256)
    var blue = [CGGammaValue](repeating: 0, count: 256)
    var samples: UInt32 = 0
    let error = CGGetDisplayTransferByTable(display.id, 256, &red, &green, &blue, &samples)
    guard error == .success, samples > 0 else { return nil }
    return GammaBaseline(
      red: red.map(Double.init),
      green: green.map(Double.init),
      blue: blue.map(Double.init),
      count: Int(samples)
    )
  }

  private func capture(_ display: DisplayInfo) -> GammaBaseline? {
    guard let table = readTable(display) else { return nil }
    let peak = table.red.max() ?? 0
    if peak < 0.9 {
      NSLog("""
      [MonitorPro] Gamma baseline for \(display.name) peaks at \(String(format: "%.2f", peak)), \
      not 1.00 — another app (BetterDisplay, f.lux, Night Shift) is probably dimming. \
      Quit it, then run: MonitorPro gamma recapture \(display.id)
      """)
    }
    return table
  }

  // MARK: Apply / restore

  /// Gamma is a single global table per display: BetterDisplay, f.lux and
  /// Night Shift all fight over it. Used only to warn the user.
  func isGammaBlockedByBetterDisplay() -> Bool {
    NSWorkspace.shared.runningApplications.contains {
      $0.bundleIdentifier == "pro.betterdisplay.BetterDisplay"
    } || NSWorkspace.shared.runningApplications.contains {
      $0.bundleIdentifier == "com.justgetflux.flux"
    }
  }

  /// dim is a 0.05...1.0 multiplier, kelvin/intensity define the warm tint.
  @discardableResult
  func apply(_ display: DisplayInfo,
             dim: Double,
             kelvin: Double,
             intensity: Double) -> Bool {
    guard let baseline = baseline(for: display) else { return false }
    let d = mpClamp(dim, 0.02, 1.0)
    let (cr, cg, cb) = ColorTemperature.multipliers(kelvin: kelvin, intensity: intensity)
    let count = min(baseline.count, 256)

    if let last = lastWrite[display.id], appliedIDs.contains(display.id),
       abs(last.dim - d) < 0.0005,
       abs(last.kelvin - kelvin) < 0.5,
       abs(last.intensity - intensity) < 0.0005,
       liveMatches(display, baseline: baseline, dim: d, cr: cr, cg: cg, cb: cb) {
      return true
    }

    var red = [CGGammaValue](repeating: 0, count: count)
    var green = [CGGammaValue](repeating: 0, count: count)
    var blue = [CGGammaValue](repeating: 0, count: count)
    for i in 0 ..< count {
      red[i] = CGGammaValue(mpClamp(baseline.red[i] * d * cr, 0, 1))
      green[i] = CGGammaValue(mpClamp(baseline.green[i] * d * cg, 0, 1))
      blue[i] = CGGammaValue(mpClamp(baseline.blue[i] * d * cb, 0, 1))
    }

    let error = CGSetDisplayTransferByTable(display.id, UInt32(count), red, green, blue)
    if error == .success {
      appliedIDs.insert(display.id)
      lastWrite[display.id] = (d, kelvin, intensity)
    }
    return error == .success
  }

  /// Restore the untouched table. Does nothing if no baseline was ever stored.
  func restore(_ display: DisplayInfo) {
    guard let baseline = store.gammaBaseline(forKey: display.prefsKey)
      ?? baselines[display.prefsKey] else { return }
    let count = min(baseline.count, 256)
    var red = [CGGammaValue](repeating: 0, count: count)
    var green = [CGGammaValue](repeating: 0, count: count)
    var blue = [CGGammaValue](repeating: 0, count: count)
    for i in 0 ..< count {
      red[i] = CGGammaValue(baseline.red[i])
      green[i] = CGGammaValue(baseline.green[i])
      blue[i] = CGGammaValue(baseline.blue[i])
    }
    _ = CGSetDisplayTransferByTable(display.id, UInt32(count), red, green, blue)
    appliedIDs.remove(display.id)
    lastWrite[display.id] = nil
  }

  /// The table was reset (mode switch, wake, display reconfiguration), so the
  /// next apply must write again even if the values are unchanged.
  func invalidateCache() {
    lastWrite.removeAll(keepingCapacity: true)
  }

  /// Another process (a CLI that has since exited) may have owned the table and
  /// wiped it on exit, so the write cache cannot be trusted. Cheap read-back is
  /// still done in `apply`, this just avoids the extra syscall.
  private func liveMatches(_ display: DisplayInfo,
                           baseline: GammaBaseline,
                           dim: Double,
                           cr: Double,
                           cg: Double,
                           cb: Double) -> Bool {
    guard let peaks = currentPeaks(display) else { return false }
    let expected = ((baseline.red.max() ?? 0) * dim * cr,
                    (baseline.green.max() ?? 0) * dim * cg,
                    (baseline.blue.max() ?? 0) * dim * cb)
    return abs(peaks.0 - expected.0) < 0.01
      && abs(peaks.1 - expected.1) < 0.01
      && abs(peaks.2 - expected.2) < 0.01
  }

  /// Max value per channel of the live gamma table (1.0 = untouched).
  func currentPeaks(_ display: DisplayInfo) -> (Double, Double, Double)? {
    guard let table = readTable(display) else { return nil }
    return (table.red.max() ?? 0, table.green.max() ?? 0, table.blue.max() ?? 0)
  }

  /// Max value of the stored baseline (should be ~1.0; lower means it was
  /// captured while another app was dimming).
  func baselinePeak(_ display: DisplayInfo) -> Double? {
    baseline(for: display)?.red.max()
  }

  /// Only restores displays this process actually modified (used on quit).
  func restoreSession() {
    for display in DisplayService.online() where appliedIDs.contains(display.id) {
      restore(display)
    }
  }

  /// Forget the stored "original" table and capture the current one. Use this
  /// after quitting another app that manipulates gamma (f.lux, BetterDisplay…).
  @discardableResult
  func recapture(_ display: DisplayInfo) -> Bool {
    store.removeGammaBaseline(forKey: display.prefsKey)
    baselines[display.prefsKey] = nil
    return baseline(for: display) != nil
  }
}
