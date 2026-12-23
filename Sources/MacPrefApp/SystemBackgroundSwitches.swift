import AppKit
import ApplicationServices
import MacPrefCore

enum SystemBackgroundSwitches {
    private typealias Controls = [String: [AXUIElement]]
    private static let settingsID = "com.apple.systempreferences"
    private static let switchPrefix = "background-switch-"

    static var authorized: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func restore(_ targets: [BackgroundSwitchRestorePlan.Target]) async throws -> [String] {
        guard !targets.isEmpty else { return [] }
        guard authorized else { throw MaintenanceFailure(L10n.tr("恢复后台开关需要辅助功能权限。")) }
        return try await withControls { try await restore(targets, using: $0) }
    }

    static func read() async throws -> [BackgroundSwitchObservation] {
        try await withControls { observations(from: $0) }
    }

    static func readVisible() -> [BackgroundSwitchObservation]? {
        guard authorized else { return nil }
        return visibleControls().map(observations)
    }

    static func set(_ desired: Bool, reference: BackgroundSwitchReference, label: String) async throws -> [BackgroundSwitchObservation] {
        try await withControls { controls in
            let identifier = switchPrefix + label
            guard reference.canChange,
                  let match = reference.match(in: observations(from: controls)), match.label == label, match.canChange,
                  let matches = controls[identifier], matches.count == 1, let control = matches.first else {
                throw MaintenanceFailure(L10n.tr("无法确认对应的后台开关。"))
            }
            guard try await restore(desired, identifier: identifier, control: control) else {
                throw MaintenanceFailure(L10n.tr("无法确认后台开关已更改。"))
            }
            let updated = observations(from: visibleControls() ?? controls)
            guard let verified = reference.match(in: updated), verified.label == label, verified.isOn == desired else {
                throw MaintenanceFailure(L10n.tr("无法确认后台开关已更改。"))
            }
            return updated
        }
    }

    private static func withControls<T>(_ work: (Controls) async throws -> T) async throws -> T {
        guard authorized else { throw MaintenanceFailure(L10n.tr("后台开关需要辅助功能权限。")) }
        if let controls = visibleControls() { return try await work(controls) }

        let returnToMacPref = await MainActor.run {
            let wasActive = NSApp?.isActive == true
            openLoginItemsSettings()
            return wasActive
        }
        defer {
            if returnToMacPref {
                Task { @MainActor in
                    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == settingsID { NSApp?.activate() }
                }
            }
        }

        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let controls = visibleControls() { return try await work(controls) }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw MaintenanceFailure(L10n.tr("无法读取系统设置中的后台开关。"))
    }

    private static func visibleControls() -> Controls? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).first,
              app.bundleURL?.path == "/System/Applications/System Settings.app" else { return nil }
        let settings = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(settings, 1)
        let frontWindow: AXUIElement? = attribute(kAXFocusedWindowAttribute, in: settings)
        guard let window: AXUIElement = frontWindow ?? attribute(kAXMainWindowAttribute, in: settings) else { return nil }
        let controls = switches(in: window)
        return controls.isEmpty ? nil : controls
    }

    private static func observations(from controls: Controls) -> [BackgroundSwitchObservation] {
        controls.keys.sorted().flatMap { identifier in
            let label = String(identifier.dropFirst(switchPrefix.count))
            return (controls[identifier] ?? []).map { element in
                let enabled: NSNumber? = attribute(kAXEnabledAttribute, in: element)
                return BackgroundSwitchObservation(label: label, isOn: switchValue(in: element), canChange: enabled?.boolValue == true)
            }
        }
    }

    private static func switches(in window: AXUIElement) -> Controls {
        var controls: Controls = [:]
        var remaining = [window]
        var visited = Set<AXUIElement>()
        let deadline = ContinuousClock.now + .seconds(2)
        while let element = remaining.popLast() {
            guard visited.count < 5_000, ContinuousClock.now < deadline else { return [:] }
            guard visited.insert(element).inserted else { continue }
            if let identifier = switchIdentifier(in: element) {
                controls[identifier, default: []].append(element)
            }
            let children: [AXUIElement] = attribute(kAXChildrenAttribute, in: element) ?? []
            remaining.append(contentsOf: children)
            if let role: String = attribute(kAXRoleAttribute, in: element), ["AXList", "AXTable", "AXOutline"].contains(role),
               let rows: [AXUIElement] = attribute(kAXRowsAttribute, in: element) {
                remaining.append(contentsOf: rows)
            }
        }
        return controls
    }

    private static func restore(_ targets: [BackgroundSwitchRestorePlan.Target], using controls: Controls) async throws -> [String] {
        var unavailable: [String] = []
        for target in targets {
            let matches = target.labels.flatMap { label in
                let identifier = switchPrefix + label
                return (controls[identifier] ?? []).map { (identifier, $0) }
            }
            guard matches.count == 1, let (identifier, control) = matches.first,
                  try await restore(target.isOn, identifier: identifier, control: control) else {
                unavailable.append(target.name)
                continue
            }
        }
        return unavailable
    }

    private static func restore(_ desired: Bool, identifier: String, control: AXUIElement) async throws -> Bool {
        guard switchIdentifier(in: control) == identifier, let current = switchValue(in: control) else { return false }
        if current == desired { return true }
        guard let enabled: NSNumber = attribute(kAXEnabledAttribute, in: control), enabled.boolValue else { return false }
        var settable = DarwinBoolean(false)
        let valueAttributeIsSettable = AXUIElementIsAttributeSettable(control, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
        let result = valueAttributeIsSettable
            ? AXUIElementSetAttributeValue(control, kAXValueAttribute as CFString, NSNumber(value: desired))
            : AXUIElementPerformAction(control, kAXPressAction as CFString)
        guard result == .success else { return false }
        for _ in 0..<12 {
            guard switchIdentifier(in: control) == identifier else { return false }
            if switchValue(in: control) == desired { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private static func switchIdentifier(in element: AXUIElement) -> String? {
        guard let identifier: String = attribute(kAXIdentifierAttribute, in: element),
              identifier.hasPrefix(switchPrefix), identifier.count > switchPrefix.count else { return nil }
        let role: String? = attribute(kAXRoleAttribute, in: element)
        let subrole: String? = attribute(kAXSubroleAttribute, in: element)
        return role == "AXSwitch" || subrole == "AXSwitch" ? identifier : nil
    }

    private static func switchValue(in element: AXUIElement) -> Bool? {
        guard let value: NSNumber = attribute(kAXValueAttribute, in: element), value == 0 || value == 1 else { return nil }
        return value.boolValue
    }

    private static func attribute<T>(_ key: String, in element: AXUIElement) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result as? T
    }
}
