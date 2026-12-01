//
//  FrameLensApp.swift
//  FrameLens
//
//  Created by Ry@ on 2026/12/01.
//

import AppKit

@main
enum FrameLensApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let controller = FrameLensController()
        application.setActivationPolicy(.accessory)
        application.delegate = controller
        withExtendedLifetime(controller) {
            application.run()
        }
    }
}
