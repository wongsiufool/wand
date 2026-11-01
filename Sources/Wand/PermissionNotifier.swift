//
//  PermissionNotifier.swift
//  Wand
//
//  One system notification when a permission is revoked while Wand runs
//

import Foundation
import UserNotifications
import WandCore

/// Design v2: a permission revoked while running does not open the onboarding window; the menu
/// bar dot and one notification ("Wand lost Accessibility access") say so. If the user has
/// declined notifications this stays silent.
enum PermissionNotifier {
    static func notifyRevoked(_ prompts: [PermissionPrompt]) {
        guard !prompts.isEmpty,
              // UNUserNotificationCenter needs a real app bundle (a bare ./Wand would crash).
              Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        if #available(macOS 10.14, *) {
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert]) { granted, _ in
                guard granted else { return }
                for prompt in prompts {
                    let content = UNMutableNotificationContent()
                    content.title = tr(prompt == .accessibility ? "notify.lostAX" : "notify.lostIM")
                    content.body = tr("notify.body")
                    let request = UNNotificationRequest(identifier: "wand.permission.\(prompt)", content: content, trigger: nil)
                    center.add(request)
                }
            }
        }
    }
}
