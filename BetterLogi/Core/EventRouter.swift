import CoreGraphics
import Foundation

/// Defense-in-depth tag written to `CGEventField.eventSourceUserData` on synthesized
/// keyboard events so any mouse event carrying the same tag is ignored if mouse-button
/// synthesis is ever added in the future.
nonisolated let betterLogiEventTag: Int64 = 0x424C_4F47_4953_4B01

/// Command for downstream keyboard synthesis.
nonisolated enum KeySynthCommand: Equatable, Sendable {
    case tap(KeyCombo)
    case keyDown(KeyCombo)
    case keyUp(KeyCombo)
}

/// Single physical keyboard edge (down or up) including full `CGEventFlags`,
/// so WindowServer, Safari, Finder, and Spaces (e.g., `⌘Ö`, `⌘Ä`, `⌃←`) recognize
/// shortcuts identically to a physical Apple keyboard.
nonisolated struct KeyStrokeEdge: Equatable, Sendable {
    let keyCode: UInt16
    let isDown: Bool
    let rawFlags: UInt64

    var flags: CGEventFlags { CGEventFlags(rawValue: rawFlags) }

    init(keyCode: UInt16, isDown: Bool, flags: CGEventFlags) {
        self.keyCode = keyCode
        self.isDown = isDown
        self.rawFlags = flags.rawValue
    }

    static let modifierOrder: [(flag: ModifierFlags, cgFlag: CGEventFlags, keyCode: UInt16)] = [
        (.control, .maskControl, 0x3B),
        (.option, .maskAlternate, 0x3A),
        (.shift, .maskShift, 0x38),
        (.command, .maskCommand, 0x37),
    ]

    private static let arrowKeyCodes: Set<UInt16> = [123, 124, 125, 126]
    private static let numpadKeyCodes: Set<UInt16> = [
        65, 67, 69, 71, 75, 76, 78, 81,
        82, 83, 84, 85, 86, 87, 88, 89, 91, 92,
    ]

    static func extraFlags(for keyCode: UInt16) -> CGEventFlags {
        if arrowKeyCodes.contains(keyCode) {
            return [.maskNumericPad, .maskSecondaryFn]
        }
        if numpadKeyCodes.contains(keyCode) {
            return .maskNumericPad
        }
        return []
    }

    /// Expands an abstract `KeySynthCommand` into the canonical sequence of modifier and key edges.
    static func expand(command: KeySynthCommand) -> [KeyStrokeEdge] {
        switch command {
        case let .tap(combo):
            let activeModifiers = modifierOrder.filter { combo.modifiers.contains($0.flag) }
            let extra = extraFlags(for: combo.keyCode)
            var currentFlags: CGEventFlags = []
            var edges: [KeyStrokeEdge] = []
            edges.reserveCapacity(activeModifiers.count * 2 + 2)

            for mod in activeModifiers {
                currentFlags.insert(mod.cgFlag)
                edges.append(KeyStrokeEdge(keyCode: mod.keyCode, isDown: true, flags: currentFlags))
            }
            let keyFlags = currentFlags.union(extra)
            edges.append(KeyStrokeEdge(keyCode: combo.keyCode, isDown: true, flags: keyFlags))
            edges.append(KeyStrokeEdge(keyCode: combo.keyCode, isDown: false, flags: keyFlags))

            for mod in activeModifiers.reversed() {
                currentFlags.remove(mod.cgFlag)
                edges.append(KeyStrokeEdge(keyCode: mod.keyCode, isDown: false, flags: currentFlags))
            }
            return edges

        case let .keyDown(combo):
            let activeModifiers = modifierOrder.filter { combo.modifiers.contains($0.flag) }
            let extra = extraFlags(for: combo.keyCode)
            var currentFlags: CGEventFlags = []
            var edges: [KeyStrokeEdge] = []
            edges.reserveCapacity(activeModifiers.count + 1)

            for mod in activeModifiers {
                currentFlags.insert(mod.cgFlag)
                edges.append(KeyStrokeEdge(keyCode: mod.keyCode, isDown: true, flags: currentFlags))
            }
            edges.append(KeyStrokeEdge(keyCode: combo.keyCode, isDown: true, flags: currentFlags.union(extra)))
            return edges

        case let .keyUp(combo):
            let activeModifiers = modifierOrder.filter { combo.modifiers.contains($0.flag) }
            let extra = extraFlags(for: combo.keyCode)
            var currentFlags = activeModifiers.reduce(into: CGEventFlags()) { $0.insert($1.cgFlag) }
            var edges: [KeyStrokeEdge] = []
            edges.reserveCapacity(activeModifiers.count + 1)

            edges.append(KeyStrokeEdge(keyCode: combo.keyCode, isDown: false, flags: currentFlags.union(extra)))
            for mod in activeModifiers.reversed() {
                currentFlags.remove(mod.cgFlag)
                edges.append(KeyStrokeEdge(keyCode: mod.keyCode, isDown: false, flags: currentFlags))
            }
            return edges
        }
    }
}

/// Observed side-button event for the live button tester in the UI.
nonisolated struct ObservedSideButton: Equatable, Sendable {
    let button: SideButton
    let isDown: Bool
}

/// Result of the pure routing decision inside the `CGEventTap` callback.
nonisolated struct RoutingOutcome: Equatable, Sendable {
    /// `true` if the original mouse event should be suppressed.
    let suppressOriginal: Bool
    /// Keyboard edges to execute in strict FIFO order.
    let edges: [KeyStrokeEdge]
    /// Populated when physical button 3 or 4 was pressed or released.
    let observedSideButton: ObservedSideButton?

    static let passThrough = RoutingOutcome(
        suppressOriginal: false,
        edges: [],
        observedSideButton: nil
    )
}

/// Deterministic, fully unit-testable routing and hold state machine.
///
/// Explicitly guards against:
/// - Re-processing events tagged with `betterLogiEventTag` (defense-in-depth)
/// - Affecting unrelated mouse buttons (buttons 0, 1, 2, etc.)
/// - Swallowing unpaired `Up` events after config or app switches
/// - Prematurely releasing shared modifiers or keys (reference counting)
/// - Stuck keys in Hold mode (`releaseHeldKeysForContextSwitch` / `resetAllTransientState`)
nonisolated struct EventRouter: Sendable {
    private struct HeldButtonState: Equatable, Sendable {
        let combo: KeyCombo
        let ownedModifiers: ModifierFlags
    }

    private(set) var config: AppConfig
    private(set) var activeApp: ActiveAppIdentity?
    private(set) var swallowedDownButtons: Set<SideButton> = []
    private var heldStates: [SideButton: HeldButtonState] = [:]
    private(set) var synthesizedKeyCounts: [UInt16: Int] = [:]
    private(set) var synthesizedModifierCounts: [ModifierFlags: Int] = [:]

    var heldCombos: [SideButton: KeyCombo] {
        heldStates.mapValues(\.combo)
    }

    init(config: AppConfig = AppConfig(), activeApp: ActiveAppIdentity? = nil) {
        self.config = config
        self.activeApp = activeApp
    }

    /// Updates configuration selectively. Returns `keyUp` edges only for buttons whose
    /// effective hold action changed, or all held keys if remapping was disabled.
    mutating func updateConfig(_ newConfig: AppConfig) -> [KeyStrokeEdge] {
        let oldEffectiveActions: [SideButton: ButtonAction] = heldStates.keys.reduce(into: [:]) { dict, button in
            dict[button] = effectiveAction(for: button)
        }
        config = newConfig
        guard newConfig.isEnabled else {
            return resetAllTransientState()
        }

        var edges: [KeyStrokeEdge] = []
        for button in SideButton.allCases {
            guard let held = heldStates[button] else { continue }
            let newAction = effectiveAction(for: button)
            let oldAction = oldEffectiveActions[button]
            if newAction != .keyCombo(held.combo, mode: .hold) || newAction != oldAction {
                heldStates.removeValue(forKey: button)
                releaseCombo(held.combo, ownedModifiers: held.ownedModifiers, physicalModifiers: [], into: &edges)
            }
        }
        return edges
    }

    /// Updates the active frontmost app. Releases currently held keys on app switch
    /// while keeping `swallowedDownButtons` so the upcoming physical mouse-up is absorbed.
    mutating func updateActiveApp(_ newApp: ActiveAppIdentity?) -> [KeyStrokeEdge] {
        guard newApp != activeApp else { return [] }
        activeApp = newApp
        return releaseHeldKeysForContextSwitch()
    }

    /// Returns the matching enabled app profile.
    /// Precedence: bundle identifier > `executableName` > `localizedName`.
    func resolveProfile(for app: ActiveAppIdentity?) -> AppProfile? {
        config.resolveProfile(for: app)
    }

    /// Resolves the effective action for a side button under the currently active app.
    func effectiveAction(for button: SideButton) -> ButtonAction {
        config.effectiveAction(for: button, activeApp: activeApp)
    }

    /// Processes an incoming `otherMouseDown` / `otherMouseUp` event.
    mutating func handleMouseButton(
        buttonNumber: Int64,
        isDown: Bool,
        userData: Int64,
        physicalModifiers: ModifierFlags = []
    ) -> RoutingOutcome {
        // Never re-process events carrying our defense-in-depth tag.
        if userData == betterLogiEventTag {
            return .passThrough
        }

        // Always pass through every button except Back (3) and Forward (4).
        guard let button = SideButton(rawValue: buttonNumber) else {
            return .passThrough
        }

        let observed = ObservedSideButton(button: button, isDown: isDown)

        if !isDown {
            if let held = heldStates.removeValue(forKey: button) {
                swallowedDownButtons.remove(button)
                var edges: [KeyStrokeEdge] = []
                releaseCombo(
                    held.combo,
                    ownedModifiers: held.ownedModifiers,
                    physicalModifiers: physicalModifiers,
                    into: &edges
                )
                return RoutingOutcome(
                    suppressOriginal: true,
                    edges: edges,
                    observedSideButton: observed
                )
            }
            if swallowedDownButtons.remove(button) != nil {
                return RoutingOutcome(
                    suppressOriginal: true,
                    edges: [],
                    observedSideButton: observed
                )
            }
            return RoutingOutcome(
                suppressOriginal: false,
                edges: [],
                observedSideButton: observed
            )
        }

        // From here on: down event for button 3 or 4.
        guard config.isEnabled else {
            return RoutingOutcome(
                suppressOriginal: false,
                edges: [],
                observedSideButton: observed
            )
        }

        switch effectiveAction(for: button) {
        case .passthrough:
            return RoutingOutcome(
                suppressOriginal: false,
                edges: [],
                observedSideButton: observed
            )

        case .disabled:
            swallowedDownButtons.insert(button)
            return RoutingOutcome(
                suppressOriginal: true,
                edges: [],
                observedSideButton: observed
            )

        case let .keyCombo(combo, mode: .tap):
            swallowedDownButtons.insert(button)
            var edges: [KeyStrokeEdge] = []
            let ownedModifiers = acquireCombo(combo, physicalModifiers: physicalModifiers, into: &edges)
            releaseCombo(combo, ownedModifiers: ownedModifiers, physicalModifiers: physicalModifiers, into: &edges)
            return RoutingOutcome(
                suppressOriginal: true,
                edges: edges,
                observedSideButton: observed
            )

        case let .keyCombo(combo, mode: .hold):
            // Release any prior unclosed hold cleanly before acquiring the new one.
            var edges: [KeyStrokeEdge] = []
            if let previous = heldStates.removeValue(forKey: button) {
                releaseCombo(
                    previous.combo,
                    ownedModifiers: previous.ownedModifiers,
                    physicalModifiers: physicalModifiers,
                    into: &edges
                )
            }
            swallowedDownButtons.insert(button)
            let ownedModifiers = acquireCombo(combo, physicalModifiers: physicalModifiers, into: &edges)
            heldStates[button] = HeldButtonState(combo: combo, ownedModifiers: ownedModifiers)
            return RoutingOutcome(
                suppressOriginal: true,
                edges: edges,
                observedSideButton: observed
            )
        }
    }

    /// Releases all currently held keys on app/context switch while keeping
    /// `swallowedDownButtons` for the still-pending physical mouse-up event.
    mutating func releaseHeldKeysForContextSwitch() -> [KeyStrokeEdge] {
        guard !heldStates.isEmpty else { return [] }
        var edges: [KeyStrokeEdge] = []
        for button in SideButton.allCases {
            guard let held = heldStates.removeValue(forKey: button) else { continue }
            releaseCombo(held.combo, ownedModifiers: held.ownedModifiers, physicalModifiers: [], into: &edges)
        }
        return edges
    }

    /// Clears all transient state (stop, pause, sleep, permission revocation,
    /// tap-timeout re-arm) and releases every held key and modifier.
    mutating func resetAllTransientState() -> [KeyStrokeEdge] {
        var edges: [KeyStrokeEdge] = []
        for button in SideButton.allCases {
            guard let held = heldStates.removeValue(forKey: button) else { continue }
            releaseCombo(held.combo, ownedModifiers: held.ownedModifiers, physicalModifiers: [], into: &edges)
        }
        swallowedDownButtons.removeAll()
        synthesizedKeyCounts.removeAll()
        synthesizedModifierCounts.removeAll()
        return edges
    }

    // MARK: - Reference Counting & Modifier Ownership

    private var activeSynthesizedModifiers: ModifierFlags {
        var active: ModifierFlags = []
        for entry in KeyStrokeEdge.modifierOrder {
            if synthesizedModifierCounts[entry.flag, default: 0] > 0 {
                active.insert(entry.flag)
            }
        }
        return active
    }

    private func currentCGFlags(externalPhysical: ModifierFlags) -> CGEventFlags {
        activeSynthesizedModifiers.union(externalPhysical).cgEventFlags
    }

    private mutating func acquireCombo(
        _ combo: KeyCombo,
        physicalModifiers: ModifierFlags,
        into edges: inout [KeyStrokeEdge]
    ) -> ModifierFlags {
        let externalPhysical = physicalModifiers.subtracting(activeSynthesizedModifiers)

        var ownedModifiers: ModifierFlags = []
        for entry in KeyStrokeEdge.modifierOrder where combo.modifiers.contains(entry.flag) {
            if synthesizedModifierCounts[entry.flag, default: 0] > 0 || !externalPhysical.contains(entry.flag) {
                ownedModifiers.insert(entry.flag)
            }
        }

        for entry in KeyStrokeEdge.modifierOrder where ownedModifiers.contains(entry.flag) {
            let previousCount = synthesizedModifierCounts[entry.flag, default: 0]
            synthesizedModifierCounts[entry.flag] = previousCount + 1
            if previousCount == 0 {
                edges.append(
                    KeyStrokeEdge(
                        keyCode: entry.keyCode,
                        isDown: true,
                        flags: currentCGFlags(externalPhysical: externalPhysical)
                    )
                )
            }
        }

        let previousKeyCount = synthesizedKeyCounts[combo.keyCode, default: 0]
        synthesizedKeyCounts[combo.keyCode] = previousKeyCount + 1
        if previousKeyCount == 0 {
            let keyFlags = currentCGFlags(externalPhysical: externalPhysical)
                .union(KeyStrokeEdge.extraFlags(for: combo.keyCode))
            edges.append(
                KeyStrokeEdge(
                    keyCode: combo.keyCode,
                    isDown: true,
                    flags: keyFlags
                )
            )
        }

        return ownedModifiers
    }

    private mutating func releaseCombo(
        _ combo: KeyCombo,
        ownedModifiers: ModifierFlags,
        physicalModifiers: ModifierFlags,
        into edges: inout [KeyStrokeEdge]
    ) {
        let externalPhysical = physicalModifiers.subtracting(activeSynthesizedModifiers)

        let keyCount = synthesizedKeyCounts[combo.keyCode, default: 0]
        if keyCount > 1 {
            synthesizedKeyCounts[combo.keyCode] = keyCount - 1
        } else if keyCount == 1 {
            let keyFlags = currentCGFlags(externalPhysical: externalPhysical)
                .union(KeyStrokeEdge.extraFlags(for: combo.keyCode))
            synthesizedKeyCounts.removeValue(forKey: combo.keyCode)
            edges.append(
                KeyStrokeEdge(
                    keyCode: combo.keyCode,
                    isDown: false,
                    flags: keyFlags
                )
            )
        }

        for entry in KeyStrokeEdge.modifierOrder.reversed() where ownedModifiers.contains(entry.flag) {
            let modCount = synthesizedModifierCounts[entry.flag, default: 0]
            if modCount > 1 {
                synthesizedModifierCounts[entry.flag] = modCount - 1
            } else if modCount == 1 {
                synthesizedModifierCounts.removeValue(forKey: entry.flag)
                edges.append(
                    KeyStrokeEdge(
                        keyCode: entry.keyCode,
                        isDown: false,
                        flags: currentCGFlags(externalPhysical: externalPhysical)
                    )
                )
            }
        }
    }
}
