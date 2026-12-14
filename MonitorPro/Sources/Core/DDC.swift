//
//  DDC.swift
//  MonitorPro
//
//  DDC/CI over the private IOAVService API (Apple Silicon). This is the same
//  transport used by MonitorControl. Only used for external displays.
//

import Foundation
import IOKit

enum DDCCore {
  static let i2cAddress: UInt32 = 0x37
  static let dataAddress: UInt32 = 0x51
  static let vcpBrightness: UInt8 = 0x10

  typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
  typealias ReadFn = @convention(c) (CFTypeRef?, UInt32, UInt32, UnsafeMutableRawPointer?, UInt32) -> kern_return_t
  typealias WriteFn = @convention(c) (CFTypeRef?, UInt32, UInt32, UnsafeMutableRawPointer?, UInt32) -> kern_return_t

  private static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
  private static let createFn: CreateFn? = symbol("IOAVServiceCreateWithService", as: CreateFn.self)
  private static let readFn: ReadFn? = symbol("IOAVServiceReadI2C", as: ReadFn.self)
  private static let writeFn: WriteFn? = symbol("IOAVServiceWriteI2C", as: WriteFn.self)

  static var isSupported: Bool {
    createFn != nil && readFn != nil && writeFn != nil
  }

  private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
    guard let handle, let pointer = dlsym(handle, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
  }

  // MARK: I/O registry helpers

  private static func entryName(_ entry: io_registry_entry_t) -> String {
    var buffer = [CChar](repeating: 0, count: 128)
    guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { return "" }
    return String(cString: buffer)
  }

  private static func property(_ entry: io_registry_entry_t,
                               _ key: String,
                               recursive: Bool = false) -> Any? {
    let options = recursive ? IOOptionBits(kIORegistryIterateRecursively) : 0
    guard let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, options) else {
      return nil
    }
    return value.takeRetainedValue()
  }

  /// Finds the DCPAVServiceProxy that belongs to a display. The IO registry
  /// walk mirrors MonitorControl: remember the last framebuffer's display
  /// attributes, then attach them to the next AV service proxy.
  static func locateService(for display: DisplayInfo) -> CFTypeRef? {
    guard isSupported, let createFn, !display.isVirtual else { return nil }

    var displayAttributes: NSDictionary?
    var patterns: [CFTypeRef] = []

    let root = IORegistryGetRootEntry(kIOMainPortDefault)
    defer { IOObjectRelease(root) }

    var iterator: io_iterator_t = 0
    guard IORegistryEntryCreateIterator(
      root,
      kIOServicePlane,
      IOOptionBits(kIORegistryIterateRecursively),
      &iterator
    ) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }

    while true {
      let entry = IOIteratorNext(iterator)
      if entry == 0 { break }
      defer { IOObjectRelease(entry) }

      let name = entryName(entry)
      if name.contains("AppleCLCD2") || name.contains("IOMobileFramebufferShim") {
        displayAttributes = property(entry, "DisplayAttributes", recursive: true) as? NSDictionary
      } else if name.contains("DCPAVServiceProxy") {
        let location = (property(entry, "Location") as? String)
          ?? (property(entry, "Location", recursive: true) as? String)
        guard location == "External" else { continue }

        var score = 0
        if let attrs = displayAttributes?["ProductAttributes"] as? NSDictionary {
          if let vendor = attrs["LegacyManufacturerID"] as? Int, vendor == Int(display.vendor) { score += 3 }
          if let product = attrs["ProductID"] as? Int, product == Int(display.model) { score += 3 }
          if let productName = attrs["ProductName"] as? String,
             productName.lowercased() == display.name.lowercased() { score += 2 }
          if let serial = attrs["SerialNumber"] as? Int, serial != 0, serial == Int(display.serial) { score += 2 }
        }

        guard let service = createFn(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
        if score >= 5 {
          return service
        }
        patterns.append(service)
      }
    }

    // Only safe fallback: a single external DDC endpoint.
    return patterns.count == 1 ? patterns[0] : nil
  }

  // MARK: DDC protocol

  private static func checksum(_ seed: UInt8, _ bytes: [UInt8]) -> UInt8 {
    bytes.reduce(seed) { $0 ^ $1 }
  }

  private static func perform(_ service: CFTypeRef,
                              send: [UInt8],
                              expectReply: Bool) -> (success: Bool, reply: [UInt8]) {
    guard let readFn, let writeFn else { return (false, []) }

    var packet = [UInt8(0x80 | (send.count + 1)), UInt8(send.count)] + send
    var seed = UInt8(i2cAddress << 1)
    if send.count != 1 { seed ^= UInt8(dataAddress) }
    packet.append(checksum(seed, packet))

    var reply = [UInt8](repeating: 0, count: 11)

    for _ in 0 ..< 5 {
      var writeSucceeded = false
      for _ in 0 ..< 2 {
        usleep(10_000)
        if writeFn(service, i2cAddress, dataAddress, &packet, UInt32(packet.count)) == 0 {
          writeSucceeded = true
        }
      }

      if expectReply {
        usleep(50_000)
        if readFn(service, i2cAddress, 0, &reply, UInt32(reply.count)) == 0 {
          let valid = checksum(0x50, Array(reply.dropLast())) == reply[reply.count - 1]
          if valid { return (true, reply) }
        }
      } else if writeSucceeded {
        return (true, reply)
      }
      usleep(20_000)
    }
    return (false, reply)
  }

  /// Reads "Get VCP Feature" (opcode 0x01) for a VCP code.
  static func read(_ service: CFTypeRef, vcp: UInt8) -> (current: UInt16, max: UInt16)? {
    let result = perform(service, send: [vcp], expectReply: true)
    guard result.success, result.reply.count >= 10 else { return nil }
    let maxValue = UInt16(result.reply[6]) * 256 + UInt16(result.reply[7])
    let current = UInt16(result.reply[8]) * 256 + UInt16(result.reply[9])
    // 0xFFFF means the reply buffer was never filled (failed/partial read).
    guard maxValue > 0, maxValue != 0xFFFF, current <= maxValue else { return nil }
    return (current, maxValue)
  }

  /// Sets a VCP value ("Set VCP Feature", opcode 0x03).
  @discardableResult
  static func write(_ service: CFTypeRef, vcp: UInt8, value: UInt16) -> Bool {
    perform(service, send: [vcp, UInt8(value >> 8), UInt8(value & 0xFF)], expectReply: false).success
  }
}

// MARK: - Apple DisplayServices brightness (built-in / Apple displays)

enum AppleBrightness {
  private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
  private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

  private static let handle = dlopen(
    "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
    RTLD_LAZY
  )
  private static let getFn: GetFn? = handle.flatMap {
    dlsym($0, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFn.self) }
  }
  private static let setFn: SetFn? = handle.flatMap {
    dlsym($0, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFn.self) }
  }

  static func get(_ id: CGDirectDisplayID) -> Double? {
    guard let getFn else { return nil }
    var value: Float = 0
    guard getFn(id, &value) == 0, value >= 0, value <= 1 else { return nil }
    return Double(value)
  }

  @discardableResult
  static func set(_ id: CGDirectDisplayID, _ value: Double) -> Bool {
    guard let setFn else { return false }
    return setFn(id, Float(mpClamp(value, 0, 1))) == 0
  }
}
