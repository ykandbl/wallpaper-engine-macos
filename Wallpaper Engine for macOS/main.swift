//
//  main.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/6/6.
//

import Cocoa

// Workshop commands do not initialize a second player, menu bar or updater.
if CommandLine.arguments.dropFirst().first == "workshop" {
    let arguments = Array(CommandLine.arguments.dropFirst(2))
    Task { @MainActor in await WorkshopCLI.run(arguments) }
    RunLoop.main.add(Port(), forMode: .default)
    RunLoop.main.run()
    exit(1)
}

NSApplication.shared.delegate = AppDelegate.shared
NSApplication.shared.run()
