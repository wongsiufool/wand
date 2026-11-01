//
//  PanelProfiles.swift
//  Wand
//
//  App profiles in the panel (FEAT-02, design ③): app icons and the "Add App Profile…" menu
//

import AppKit
import UniformTypeIdentifiers
import WandCore

enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    /// The app's icon at sidebar size, or a generic app icon when it is not installed.
    static func icon(forBundleID id: String, size: CGFloat = 18) -> NSImage? {
        if let cached = cache[id] { return cached }
        let image: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            // QA E3: the system's generic application icon for an app that is not installed.
            image = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        let sized = image.copy() as? NSImage ?? image
        sized.size = NSSize(width: size, height: size)
        cache[id] = sized
        return sized
    }
}

/// The menu "Add App Profile…" opens (design: running apps with icons, then "Choose Other…").
final class AddProfileMenu: NSObject {
    /// (bundle id, name) of the chosen app.
    var onChoose: ((String, String) -> Void)?
    private let existing: Set<String>

    init(existing: Set<String>) {
        self.existing = existing
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: tr("profile.add.running"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let own = Bundle.main.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != own }
            .filter { !existing.contains($0.bundleIdentifier ?? "") }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        for app in running {
            guard let id = app.bundleIdentifier else { continue }
            let name = app.localizedName ?? InstalledApps.displayName(forBundleID: id)
            let item = NSMenuItem(title: name, action: #selector(chosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [id, name]
            item.image = AppIcons.icon(forBundleID: id, size: 16)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: tr("profile.add.other"), action: #selector(chooseOther), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
        return menu
    }

    @objc private func chosen(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        onChoose?(pair[0], pair[1])
    }

    @objc private func chooseOther() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedFileTypes = ["app"]
        panel.allowsMultipleSelection = false
        panel.prompt = tr("profile.add.choose")
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        guard id != Bundle.main.bundleIdentifier else { return }
        onChoose?(id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }
}
