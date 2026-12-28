import CoreGraphics
import Foundation
import Testing
@testable import BetterLogi

@Suite("EventRouter")
nonisolated struct EventRouterTests {
    private let cmdOem = KeyCombo(keyCode: 41, modifiers: .command, displayLabel: "⌘Ö")
    private let cmdAe = KeyCombo(keyCode: 39, modifiers: .command, displayLabel: "⌘Ä")
    private let keyR = KeyCombo(keyCode: 15, modifiers: [], displayLabel: "R")
    private let keyT = KeyCombo(keyCode: 17, modifiers: [], displayLabel: "T")
    private let cmdR = KeyCombo(keyCode: 15, modifiers: .command, displayLabel: "⌘R")
    private let cmdT = KeyCombo(keyCode: 17, modifiers: .command, displayLabel: "⌘T")

    @Test("Global tap mapping emits tap on down and swallows matching up")
    func globalTapMapping() {
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(cmdOem, mode: .tap),
                forward: .keyCombo(cmdAe, mode: .tap)
            )
        )
        var router = EventRouter(config: config)

        let down = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(down.suppressOriginal == true)
        #expect(down.edges == KeyStrokeEdge.expand(command: .tap(cmdOem)))
        #expect(down.observedSideButton == ObservedSideButton(button: .back, isDown: true))

        let up = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(up.suppressOriginal == true)
        #expect(up.edges.isEmpty)
        #expect(up.observedSideButton == ObservedSideButton(button: .back, isDown: false))
    }

    @Test("Hold mapping emits keyDown and matching keyUp")
    func holdMapping() {
        let xcodeProfile = AppProfile(
            displayName: "Xcode",
            matcher: .processName("Xcode"),
            back: .override(.keyCombo(keyR, mode: .hold)),
            forward: .override(.keyCombo(keyT, mode: .hold))
        )
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(back: .passthrough, forward: .passthrough),
            appProfiles: [xcodeProfile]
        )
        let xcodeApp = ActiveAppIdentity(
            bundleIdentifier: nil,
            executableName: "xcode",
            localizedName: "Xcode",
            bundlePath: nil
        )
        var router = EventRouter(config: config, activeApp: xcodeApp)

        let downR = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(downR.suppressOriginal == true)
        #expect(downR.edges == KeyStrokeEdge.expand(command: .keyDown(keyR)))

        let upR = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(upR.suppressOriginal == true)
        #expect(upR.edges == KeyStrokeEdge.expand(command: .keyUp(keyR)))

        let downT = router.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)
        #expect(downT.suppressOriginal == true)
        #expect(downT.edges == KeyStrokeEdge.expand(command: .keyDown(keyT)))

        let upT = router.handleMouseButton(buttonNumber: 4, isDown: false, userData: 0)
        #expect(upT.suppressOriginal == true)
        #expect(upT.edges == KeyStrokeEdge.expand(command: .keyUp(keyT)))
    }

    @Test("Switching app releases held keys to prevent stuck keys")
    func stuckKeyProtectionOnAppSwitch() {
        let xcodeProfile = AppProfile(
            displayName: "Xcode",
            matcher: .processName("Xcode"),
            back: .override(.keyCombo(keyR, mode: .hold)),
            forward: .inheritGlobal
        )
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(back: .keyCombo(cmdOem, mode: .tap), forward: .passthrough),
            appProfiles: [xcodeProfile]
        )
        let xcodeApp = ActiveAppIdentity(
            bundleIdentifier: nil,
            executableName: "Xcode",
            localizedName: "Xcode",
            bundlePath: nil
        )
        let safariApp = ActiveAppIdentity(
            bundleIdentifier: "com.apple.Safari",
            executableName: "Safari",
            localizedName: "Safari",
            bundlePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
        )
        var router = EventRouter(config: config, activeApp: xcodeApp)

        let down = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(down.edges == KeyStrokeEdge.expand(command: .keyDown(keyR)))

        let released = router.updateActiveApp(safariApp)
        #expect(released == KeyStrokeEdge.expand(command: .keyUp(keyR)))

        // The subsequent physical up belongs to the already swallowed down and
        // must not emit a duplicate keyUp.
        let lateUp = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(lateUp.suppressOriginal == true)
        #expect(lateUp.edges.isEmpty)
    }

    @Test("Bundle ID match takes precedence, inheritGlobal falls back, disabled profile is ignored")
    func profileResolutionPriorityAndInheritance() {
        let processFallback = AppProfile(
            displayName: "Safari Process",
            matcher: .processName("Safari"),
            isEnabled: true,
            back: .override(.disabled),
            forward: .inheritGlobal
        )
        let bundleExact = AppProfile(
            displayName: "Safari Bundle",
            matcher: .bundleIdentifier("com.apple.safari"),
            isEnabled: true,
            back: .override(.keyCombo(keyR, mode: .tap)),
            forward: .inheritGlobal
        )
        let disabledProfile = AppProfile(
            displayName: "Disabled Notes",
            matcher: .bundleIdentifier("com.apple.Notes"),
            isEnabled: false,
            back: .override(.disabled),
            forward: .override(.disabled)
        )
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(cmdOem, mode: .tap),
                forward: .keyCombo(cmdAe, mode: .tap)
            ),
            appProfiles: [processFallback, bundleExact, disabledProfile]
        )

        let safari = ActiveAppIdentity(
            bundleIdentifier: "com.apple.Safari",
            executableName: "Safari",
            localizedName: "Safari",
            bundlePath: nil
        )
        let notes = ActiveAppIdentity(
            bundleIdentifier: "com.apple.Notes",
            executableName: "Notes",
            localizedName: "Notizen",
            bundlePath: nil
        )

        let safariRouter = EventRouter(config: config, activeApp: safari)
        #expect(safariRouter.resolveProfile(for: safari)?.id == bundleExact.id)
        #expect(safariRouter.effectiveAction(for: .back) == .keyCombo(keyR, mode: .tap))
        #expect(safariRouter.effectiveAction(for: .forward) == .keyCombo(cmdAe, mode: .tap))

        let notesRouter = EventRouter(config: config, activeApp: notes)
        #expect(notesRouter.resolveProfile(for: notes) == nil)
        #expect(notesRouter.effectiveAction(for: .back) == .keyCombo(cmdOem, mode: .tap))
        #expect(notesRouter.effectiveAction(for: .forward) == .keyCombo(cmdAe, mode: .tap))
    }

    @Test("Buttons 0, 1, 2 and self-tagged events always pass through untouched")
    func isolationAndLoopProtection() {
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(cmdOem, mode: .tap),
                forward: .keyCombo(cmdAe, mode: .tap)
            )
        )
        var router = EventRouter(config: config)

        for button in [Int64(0), 1, 2, 5, 6] {
            #expect(router.handleMouseButton(buttonNumber: button, isDown: true, userData: 0) == .passThrough)
            #expect(router.handleMouseButton(buttonNumber: button, isDown: false, userData: 0) == .passThrough)
        }

        // Eigene synthetische Events (Magic-Tag) niemals abfangen.
        #expect(router.handleMouseButton(buttonNumber: 3, isDown: true, userData: betterLogiEventTag) == .passThrough)
        #expect(router.handleMouseButton(buttonNumber: 4, isDown: false, userData: betterLogiEventTag) == .passThrough)
    }

    @Test("Pausing resets all transient state, releases held keys, and passes through subsequent clicks")
    func pauseBehavior() {
        var config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(back: .keyCombo(keyR, mode: .hold), forward: .passthrough)
        )
        var router = EventRouter(config: config)

        _ = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(router.swallowedDownButtons == [.back])

        config.isEnabled = false
        let released = router.updateConfig(config)
        #expect(released == KeyStrokeEdge.expand(command: .keyUp(keyR)))
        #expect(router.swallowedDownButtons.isEmpty)
        #expect(router.heldCombos.isEmpty)

        // After a full reset, the up event of a previously pressed button is not swallowed.
        let lateUp = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(lateUp.suppressOriginal == false)
        #expect(lateUp.edges.isEmpty)

        let nextDown = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(nextDown.suppressOriginal == false)
        #expect(nextDown.edges.isEmpty)
        #expect(nextDown.observedSideButton == ObservedSideButton(button: .back, isDown: true))
    }

    @Test("Unpaired up event passes through safely")
    func unpairedUpPassesThrough() {
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(back: .disabled, forward: .disabled)
        )
        var router = EventRouter(config: config)

        let up = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(up.suppressOriginal == false)
        #expect(up.edges.isEmpty)
    }

    @Test("Simultaneous holds sharing modifiers keep shared modifier pressed until final release")
    func simultaneousHoldsSharingModifiers() {
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(cmdR, mode: .hold),
                forward: .keyCombo(cmdT, mode: .hold)
            )
        )
        var router = EventRouter(config: config)

        let backDown = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(backDown.edges == [
            KeyStrokeEdge(keyCode: 0x37, isDown: true, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: .maskCommand),
        ])

        let forwardDown = router.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)
        #expect(forwardDown.edges == [
            KeyStrokeEdge(keyCode: 17, isDown: true, flags: .maskCommand),
        ])
        #expect(router.synthesizedModifierCounts[.command] == 2)

        let backUp = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(backUp.edges == [
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: .maskCommand),
        ])
        #expect(router.synthesizedModifierCounts[.command] == 1)

        let forwardUp = router.handleMouseButton(buttonNumber: 4, isDown: false, userData: 0)
        #expect(forwardUp.edges == [
            KeyStrokeEdge(keyCode: 17, isDown: false, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 0x37, isDown: false, flags: []),
        ])
        #expect(router.synthesizedModifierCounts.isEmpty)
        #expect(router.synthesizedKeyCounts.isEmpty)
    }

    @Test("Duplicate holds on same key reference-count keyDown and keyUp")
    func duplicateHoldsOnSameKey() {
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .keyCombo(keyR, mode: .hold)
            )
        )
        var router = EventRouter(config: config)

        let backDown = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        #expect(backDown.edges == [KeyStrokeEdge(keyCode: 15, isDown: true, flags: [])])

        let forwardDown = router.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)
        #expect(forwardDown.edges.isEmpty)
        #expect(router.synthesizedKeyCounts[15] == 2)

        let backUp = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(backUp.edges.isEmpty)
        #expect(router.synthesizedKeyCounts[15] == 1)

        let forwardUp = router.handleMouseButton(buttonNumber: 4, isDown: false, userData: 0)
        #expect(forwardUp.edges == [KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])])
        #expect(router.synthesizedKeyCounts.isEmpty)
    }

    @Test("Tap during active hold preserves shared modifier and same held key")
    func tapDuringHoldPreservation() {
        // Fall A: ⌘R gehalten + ⌘T getippt
        var routerA = EventRouter(
            config: AppConfig(
                isEnabled: true,
                global: GlobalBindings(
                    back: .keyCombo(cmdR, mode: .hold),
                    forward: .keyCombo(cmdT, mode: .tap)
                )
            )
        )
        _ = routerA.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)

        let tapT = routerA.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0, physicalModifiers: .command)
        #expect(tapT.edges == [
            KeyStrokeEdge(keyCode: 17, isDown: true, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 17, isDown: false, flags: .maskCommand),
        ])
        #expect(routerA.synthesizedModifierCounts[.command] == 1)

        let tapTUp = routerA.handleMouseButton(buttonNumber: 4, isDown: false, userData: 0, physicalModifiers: .command)
        #expect(tapTUp.suppressOriginal == true)
        #expect(tapTUp.edges.isEmpty)

        let releaseR = routerA.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0, physicalModifiers: .command)
        #expect(releaseR.edges == [
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 0x37, isDown: false, flags: []),
        ])

        // Fall B: R gehalten + R getippt
        var routerB = EventRouter(
            config: AppConfig(
                isEnabled: true,
                global: GlobalBindings(
                    back: .keyCombo(keyR, mode: .hold),
                    forward: .keyCombo(keyR, mode: .tap)
                )
            )
        )
        _ = routerB.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        let tapR = routerB.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)
        #expect(tapR.edges.isEmpty)
        #expect(routerB.synthesizedKeyCounts[15] == 1)

        let releaseHeldR = routerB.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(releaseHeldR.edges == [KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])])
    }

    @Test("Physical keyboard modifiers are preserved and LiveKeyEventPoster feedback flags do not stick modifiers")
    func physicalModifiersAndFeedbackLoopImmunity() {
        // Externally physically held Shift + Command must neither be synthesized nor released.
        var externalRouter = EventRouter(
            config: AppConfig(
                isEnabled: true,
                global: GlobalBindings(
                    back: .keyCombo(keyR, mode: .tap),
                    forward: .keyCombo(cmdT, mode: .tap)
                )
            )
        )

        let rWithPhysicalShift = externalRouter.handleMouseButton(
            buttonNumber: 3,
            isDown: true,
            userData: 0,
            physicalModifiers: .shift
        )
        #expect(rWithPhysicalShift.edges == [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: .maskShift),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: .maskShift),
        ])

        let cmdTWithPhysicalCmd = externalRouter.handleMouseButton(
            buttonNumber: 4,
            isDown: true,
            userData: 0,
            physicalModifiers: [.command, .shift]
        )
        #expect(cmdTWithPhysicalCmd.edges == [
            KeyStrokeEdge(keyCode: 17, isDown: true, flags: [.maskShift, .maskCommand]),
            KeyStrokeEdge(keyCode: 17, isDown: false, flags: [.maskShift, .maskCommand]),
        ])
        #expect(externalRouter.synthesizedModifierCounts.isEmpty)

        // Feedback-loop immunity: LiveKeyEventPoster sets Cmd on .hidSystemState; on mouse-up
        // so macOS reports `physicalModifiers: .command`. Command must still be released!
        var feedbackRouter = EventRouter(
            config: AppConfig(
                isEnabled: true,
                global: GlobalBindings(back: .keyCombo(cmdR, mode: .hold), forward: .passthrough)
            )
        )
        let holdDown = feedbackRouter.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0, physicalModifiers: [])
        #expect(holdDown.edges == [
            KeyStrokeEdge(keyCode: 0x37, isDown: true, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: .maskCommand),
        ])

        let holdUpWithFeedbackFlags = feedbackRouter.handleMouseButton(
            buttonNumber: 3,
            isDown: false,
            userData: 0,
            physicalModifiers: .command
        )
        #expect(holdUpWithFeedbackFlags.edges == [
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 0x37, isDown: false, flags: []),
        ])
        #expect(feedbackRouter.synthesizedModifierCounts.isEmpty)
        #expect(feedbackRouter.synthesizedKeyCounts.isEmpty)
    }

    @Test("Context switch keeps swallowedDownButtons while resetAllTransientState clears them")
    func contextSwitchVsResetAllTransientState() {
        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .disabled
            )
        )

        var routerA = EventRouter(config: config)
        _ = routerA.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        _ = routerA.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)

        let contextEdges = routerA.releaseHeldKeysForContextSwitch()
        #expect(contextEdges == [KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])])
        #expect(routerA.swallowedDownButtons == [.back, .forward])
        #expect(routerA.heldCombos.isEmpty)
        #expect(routerA.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0).suppressOriginal == true)
        #expect(routerA.handleMouseButton(buttonNumber: 4, isDown: false, userData: 0).suppressOriginal == true)

        var routerB = EventRouter(config: config)
        _ = routerB.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        _ = routerB.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)

        let resetEdges = routerB.resetAllTransientState()
        #expect(resetEdges == [KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])])
        #expect(routerB.swallowedDownButtons.isEmpty)
        #expect(routerB.heldCombos.isEmpty)
        #expect(routerB.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0).suppressOriginal == false)
    }

    @Test("Targeted updateConfig releases only affected held buttons")
    func targetedUpdateConfig() {
        let initialConfig = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .keyCombo(keyT, mode: .hold)
            )
        )
        var router = EventRouter(config: initialConfig)

        _ = router.handleMouseButton(buttonNumber: 3, isDown: true, userData: 0)
        _ = router.handleMouseButton(buttonNumber: 4, isDown: true, userData: 0)

        let updatedConfig = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .passthrough
            )
        )
        let configEdges = router.updateConfig(updatedConfig)
        #expect(configEdges == [KeyStrokeEdge(keyCode: 17, isDown: false, flags: [])])
        #expect(router.heldCombos == [.back: keyR])
        #expect(router.synthesizedKeyCounts == [15: 1])

        let upBack = router.handleMouseButton(buttonNumber: 3, isDown: false, userData: 0)
        #expect(upBack.edges == [KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])])
        #expect(router.synthesizedKeyCounts.isEmpty)
    }
}

@Suite("KeyStrokeEdge")
nonisolated struct KeyStrokeEdgeTests {
    @Test("Command chord tap emits explicit modifier down and up edges")
    func commandTapEmitsModifierEdges() {
        let cmdOem = KeyCombo(keyCode: 41, modifiers: .command, displayLabel: "⌘Ö")
        let edges = KeyStrokeEdge.expand(command: .tap(cmdOem))

        #expect(edges == [
            KeyStrokeEdge(keyCode: 0x37, isDown: true, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 41, isDown: true, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 41, isDown: false, flags: .maskCommand),
            KeyStrokeEdge(keyCode: 0x37, isDown: false, flags: []),
        ])
    }

    @Test("Multiple modifiers press in canonical order and release in reverse")
    func multiModifierOrdering() {
        let ctrlShiftTab = KeyCombo(keyCode: 48, modifiers: [.control, .shift], displayLabel: "⌃⇧⇥")
        let edges = KeyStrokeEdge.expand(command: .tap(ctrlShiftTab))

        #expect(edges == [
            KeyStrokeEdge(keyCode: 0x3B, isDown: true, flags: .maskControl),
            KeyStrokeEdge(keyCode: 0x38, isDown: true, flags: [.maskControl, .maskShift]),
            KeyStrokeEdge(keyCode: 48, isDown: true, flags: [.maskControl, .maskShift]),
            KeyStrokeEdge(keyCode: 48, isDown: false, flags: [.maskControl, .maskShift]),
            KeyStrokeEdge(keyCode: 0x38, isDown: false, flags: .maskControl),
            KeyStrokeEdge(keyCode: 0x3B, isDown: false, flags: []),
        ])
    }

    @Test("Single bare key hold emits only down/up without modifier edges")
    func bareKeyHoldHasNoModifiers() {
        let keyR = KeyCombo(keyCode: 15, modifiers: [], displayLabel: "R")
        #expect(KeyStrokeEdge.expand(command: .keyDown(keyR)) == [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
        ])
        #expect(KeyStrokeEdge.expand(command: .keyUp(keyR)) == [
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
        ])
    }

    @Test("Arrow key chords include numericPad and secondaryFn flags")
    func arrowKeyIncludesRequiredSystemFlags() {
        let ctrlLeft = KeyCombo(keyCode: 123, modifiers: .control, displayLabel: "⌃←")
        let edges = KeyStrokeEdge.expand(command: .tap(ctrlLeft))

        let expectedKeyFlags: CGEventFlags = [.maskControl, .maskNumericPad, .maskSecondaryFn]
        #expect(edges == [
            KeyStrokeEdge(keyCode: 0x3B, isDown: true, flags: .maskControl),
            KeyStrokeEdge(keyCode: 123, isDown: true, flags: expectedKeyFlags),
            KeyStrokeEdge(keyCode: 123, isDown: false, flags: expectedKeyFlags),
            KeyStrokeEdge(keyCode: 0x3B, isDown: false, flags: []),
        ])
    }

    @Test("L3: KeyCombo equality and hashing ignore displayLabel")
    func keyComboIdentityIgnoresDisplayLabel() {
        let german = KeyCombo(keyCode: 41, modifiers: .command, displayLabel: "⌘Ö")
        let english = KeyCombo(keyCode: 41, modifiers: .command, displayLabel: "⌘;")
        let other = KeyCombo(keyCode: 39, modifiers: .command, displayLabel: "⌘Ä")

        #expect(german == english)
        #expect(german.hashValue == english.hashValue)
        #expect(german != other)
    }
}
