//
//  HardwareBrightness.swift
//  MonitorPro
//
//  Real backlight brightness where possible: Apple DisplayServices for
//  built-in displays, DDC/CI for external ones. Falls back to gamma dimming
//  (handled by DisplayController).
//

import Foundation
import CoreGraphics

enum BrightnessMethod: String {
  case none
  case apple
  case ddc
}

final class HardwareBrightness {
  static let shared = HardwareBrightness()

  private var methods: [String: BrightnessMethod] = [:]
  private var services: [String: CFTypeRef] = [:]
  private var maxima: [String: UInt16] = [:]
  private var lastRaw: [String: UInt16] = [:]
  private var probeTimes: [String: Date] = [:]
  private let queue = DispatchQueue(label: "local.monitorpro.ddc", qos: .userInitiated)

  // MARK: Detection

  func method(for display: DisplayInfo) -> BrightnessMethod {
    if let method = methods[display.prefsKey] { return method }
    // A failed probe is retried at most every 10 s: the first DDC read after a
    // mode switch or wake can fail, and caching .none forever would silently
    // downgrade the display to gamma dimming.
    if let last = probeTimes[display.prefsKey], Date().timeIntervalSince(last) < 10 {
      return .none
    }
    probeTimes[display.prefsKey] = Date()
    let method = detect(display)
    if method != .none {
      methods[display.prefsKey] = method
    }
    return method
  }

  /// Drop cached DDC services for displays that are gone. Keeps retained
  /// IOAVService handles from piling up and going stale after unplug/replug.
  func prune(keeping keys: Set<String>) {
    for key in methods.keys where !keys.contains(key) {
      methods[key] = nil
      services[key] = nil
      maxima[key] = nil
      lastRaw[key] = nil
      probeTimes[key] = nil
    }
  }

  private func detect(_ display: DisplayInfo) -> BrightnessMethod {
    guard !display.isVirtual else { return .none }

    if display.isBuiltin {
      if AppleBrightness.get(display.id) != nil { return .apple }
      return .none
    }

    guard DDCCore.isSupported,
          let service = DDCCore.locateService(for: display),
          let reading = DDCCore.read(service, vcp: DDCCore.vcpBrightness),
          reading.max > 0 else {
      return .none
    }
    services[display.prefsKey] = service
    maxima[display.prefsKey] = reading.max
    return .ddc
  }

  // MARK: Reading

  func currentPercent(_ display: DisplayInfo) -> Double? {
    switch method(for: display) {
    case .apple:
      return AppleBrightness.get(display.id).map { $0 * 100 }
    case .ddc:
      guard let reading = ddcReading(display), reading.max > 0 else { return nil }
      return Double(reading.current) / Double(reading.max) * 100
    case .none:
      return nil
    }
  }

  func ddcReading(_ display: DisplayInfo) -> (current: UInt16, max: UInt16)? {
    let key = display.prefsKey
    if let service = services[key] {
      return DDCCore.read(service, vcp: DDCCore.vcpBrightness)
    }
    guard DDCCore.isSupported, let service = DDCCore.locateService(for: display) else { return nil }
    services[key] = service
    return DDCCore.read(service, vcp: DDCCore.vcpBrightness)
  }

  // MARK: Setting

  /// percent: 0...100. DDC writes are asynchronous and de-duplicated.
  func set(_ display: DisplayInfo, percent: Double) {
    let value = mpClamp(percent, 0, 100)
    switch method(for: display) {
    case .apple:
      AppleBrightness.set(display.id, value / 100)
    case .ddc:
      let key = display.prefsKey
      guard let service = services[key] else { return }
      let maxValue = maxima[key] ?? 100
      let raw = UInt16((value / 100 * Double(maxValue)).rounded())
      if lastRaw[key] == raw { return }
      lastRaw[key] = raw
      queue.async {
        _ = DDCCore.write(service, vcp: DDCCore.vcpBrightness, value: raw)
      }
    case .none:
      break
    }
  }

  /// Direct DDC write used by the CLI diagnostics command.
  @discardableResult
  func rawDDCSet(_ display: DisplayInfo, percent: Double) -> Bool {
    guard let service = services[display.prefsKey] ?? DDCCore.locateService(for: display) else { return false }
    services[display.prefsKey] = service
    var maxValue: UInt16 = 100
    if let reading = DDCCore.read(service, vcp: DDCCore.vcpBrightness) {
      maxima[display.prefsKey] = reading.max
      maxValue = reading.max
    }
    let raw = UInt16((mpClamp(percent, 0, 100) / 100 * Double(maxValue)).rounded())
    return DDCCore.write(service, vcp: DDCCore.vcpBrightness, value: raw)
  }
}
