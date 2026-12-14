//
//  main.swift
//  MonitorPro
//

import Cocoa

let arguments = Array(CommandLine.arguments.dropFirst())
if !arguments.isEmpty {
  exit(CLI.run(arguments))
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
