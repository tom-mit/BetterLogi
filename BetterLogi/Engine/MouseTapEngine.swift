import ApplicationServices
import CoreFoundation
import CoreGraphics
import Darwin
import Dispatch
import Foundation
import os

/// Runtime health status of the minimal `CGEventTap`.
nonisolated enum TapHealthStatus: Equatable, Sendable {
    case stopped
    case running
    case permissionDenied
    case rearmBudgetExceeded
    case failed(String)

    var displayText: String {
        switch self {
        case .stopped: String(localized: "Gestoppt")
        case .running: String(localized: "Aktiv")
        case .permissionDenied: String(localized: "Bedienungshilfen fehlen")
        case .rearmBudgetExceeded: String(localized: "Zu oft deaktiviert (Schutzmodus)")
        case let .failed(reason): String(localized: "Fehler: \(reason)")
        }
    }
}

/// Abstracted control interface for an active tap port and its worker run loop
/// (production + test seam).
nonisolated protocol TapPortControl: Sendable {
    func enable()
    /// Thread-safe cross-thread stop request. Must NOT mutate run-loop sources or invalidate the port.
    func requestStop()
    /// Worker-thread-only teardown of run-loop source and mach port.
    func disableAndInvalidate()
    func stopRunLoop()
}

private nonisolated final class LiveTapPortControl: TapPortControl, @unchecked Sendable {
    let machPort: CFMachPort
    let runLoopSource: CFRunLoopSource
    let runLoop: CFRunLoop

    init(machPort: CFMachPort, runLoopSource: CFRunLoopSource, runLoop: CFRunLoop) {
        self.machPort = machPort
        self.runLoopSource = runLoopSource
        self.runLoop = runLoop
    }

    func enable() {
        CGEvent.tapEnable(tap: machPort, enable: true)
    }

    func requestStop() {
        // Only invoke documented thread-safe primitives from another thread:
        // disable the tap, schedule a run-loop stop on the worker thread, stop, and wake.
        CGEvent.tapEnable(tap: machPort, enable: false)
        let targetRunLoop = runLoop
        CFRunLoopPerformBlock(targetRunLoop, CFRunLoopMode.commonModes.rawValue) {
            CFRunLoopStop(targetRunLoop)
        }
        CFRunLoopStop(targetRunLoop)
        CFRunLoopWakeUp(targetRunLoop)
    }

    func disableAndInvalidate() {
        CGEvent.tapEnable(tap: machPort, enable: false)
        CFRunLoopRemoveSource(runLoop, runLoopSource, .commonModes)
        CFRunLoopSourceInvalidate(runLoopSource)
        CFMachPortInvalidate(machPort)
    }

    func stopRunLoop() {
        CFRunLoopStop(runLoop)
    }
}

private nonisolated struct WorkerThreadRef: @unchecked Sendable {
    let raw: pthread_t
}

/// Per-generation worker context shared with the `CGEventTap` callback.
nonisolated final class TapWorkerContext: @unchecked Sendable {
    let generation: UInt64
    fileprivate let engine: MouseTapEngine
    private let exitGroup: DispatchGroup
    private let exitSignaled = OSAllocatedUnfairLock(initialState: false)

    fileprivate init(generation: UInt64, engine: MouseTapEngine, exitGroup: DispatchGroup) {
        self.generation = generation
        self.engine = engine
        self.exitGroup = exitGroup
    }

    @discardableResult
    func activate(handles: any TapPortControl) -> Bool {
        engine.activateWorker(
            context: self,
            handles: handles,
            workerThread: WorkerThreadRef(raw: pthread_self())
        )
    }

    func failStartup(status: TapHealthStatus) {
        engine.failWorkerStartup(context: self, status: status)
        signalExitOnce()
    }

    func finish() {
        engine.completeWorkerCleanup(generation: generation)
        signalExitOnce()
    }

    fileprivate func signalExitOnce() {
        let shouldLeave = exitSignaled.withLock { alreadySignaled in
            if alreadySignaled { return false }
            alreadySignaled = true
            return true
        }
        if shouldLeave {
            exitGroup.leave()
        }
    }
}

/// Minimal, zero-network macOS `CGEventTap` hosted on a dedicated `CFRunLoop` thread.
///
/// Security invariant: subscribes **exclusively** to `otherMouseDown` and `otherMouseUp`.
/// Keyboard events (`keyDown`/`keyUp`/`flagsChanged`), pointer motion, scrolling, and
/// primary/secondary clicks never enter this process.
nonisolated final class MouseTapEngine: Sendable {
    private static let logger = Logger(subsystem: "local.BetterLogi", category: "EventTap")

    /// Exact minimal event mask: auxiliary mouse buttons only (including buttons 3 and 4).
    static let minimalEventMask: CGEventMask =
        (CGEventMask(1) << CGEventType.otherMouseDown.rawValue) |
        (CGEventMask(1) << CGEventType.otherMouseUp.rawValue)

    private enum LifecyclePhase {
        case stopped
        case starting(generation: UInt64, exitGroup: DispatchGroup)
        case running(generation: UInt64, handles: any TapPortControl, exitGroup: DispatchGroup, workerThread: WorkerThreadRef?)
        case stopping(generation: UInt64, exitGroup: DispatchGroup, workerThread: WorkerThreadRef?, emitStoppedOnExit: Bool)
    }

    private struct EngineState: @unchecked Sendable {
        var router: EventRouter
        var phase: LifecyclePhase = .stopped
        var generation: UInt64 = 0
        var statusToken: UInt64 = 0
        var rearmTimestamps: [Date] = []
        var pendingRestart = false
    }

    private let state: OSAllocatedUnfairLock<EngineState>
    private let sink: any KeyEdgeSink
    private let trustCheck: @Sendable () -> Bool
    private let tapWorkerLauncher: (@Sendable (TapWorkerContext) -> Void)?
    private let onLiveButtonEvent: @Sendable (SideButton, Bool) -> Void
    private let onStatusChange: @Sendable (TapHealthStatus, UInt64) -> Void

    private let maxRearmsInWindow = 5
    private let rearmWindowSeconds: TimeInterval = 10

    init(
        initialConfig: AppConfig,
        initialActiveApp: ActiveAppIdentity?,
        sink: any KeyEdgeSink = KeySynthesizer(),
        trustCheck: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        tapWorkerLauncher: (@Sendable (TapWorkerContext) -> Void)? = nil,
        onLiveButtonEvent: @escaping @Sendable (SideButton, Bool) -> Void,
        onStatusChange: @escaping @Sendable (TapHealthStatus, UInt64) -> Void
    ) {
        self.state = OSAllocatedUnfairLock(
            initialState: EngineState(
                router: EventRouter(config: initialConfig, activeApp: initialActiveApp)
            )
        )
        self.sink = sink
        self.trustCheck = trustCheck
        self.tapWorkerLauncher = tapWorkerLauncher
        self.onLiveButtonEvent = onLiveButtonEvent
        self.onStatusChange = onStatusChange
    }

    func updateConfig(_ config: AppConfig) {
        state.withLock { shared in
            let edges = shared.router.updateConfig(config)
            if !edges.isEmpty {
                sink.enqueue(edges)
            }
        }
    }

    func updateActiveApp(_ app: ActiveAppIdentity?) {
        state.withLock { shared in
            let edges = shared.router.updateActiveApp(app)
            if !edges.isEmpty {
                sink.enqueue(edges)
            }
        }
    }

    func start() {
        guard trustCheck() else {
            let token = state.withLock { shared in
                shared.pendingRestart = false
                shared.statusToken &+= 1
                return shared.statusToken
            }
            Self.logger.warning("Tap start aborted: accessibility permission missing")
            onStatusChange(.permissionDenied, token)
            return
        }

        let context: TapWorkerContext? = state.withLock { shared in
            switch shared.phase {
            case .starting, .running:
                return nil
            case .stopping:
                // Never spawn a second worker while the previous one is still exiting.
                shared.pendingRestart = true
                return nil
            case .stopped:
                shared.pendingRestart = false
                shared.generation &+= 1
                let newGen = shared.generation
                shared.rearmTimestamps.removeAll()
                let exitGroup = DispatchGroup()
                exitGroup.enter()
                shared.phase = .starting(generation: newGen, exitGroup: exitGroup)
                return TapWorkerContext(generation: newGen, engine: self, exitGroup: exitGroup)
            }
        }

        guard let context else { return }
        launchWorker(context: context)
    }

    private func launchWorker(context: TapWorkerContext) {
        Self.logger.info("Tap starting (generation: \(context.generation, privacy: .public))")

        if let tapWorkerLauncher {
            tapWorkerLauncher(context)
        } else {
            let thread = Thread {
                Self.runTapThread(context: context)
            }
            thread.name = "BetterLogi.EventTap"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
    }

    func stop(waitForExit: Bool = false) {
        struct StopTransition: Sendable {
            let handles: (any TapPortControl)?
            let exitGroup: DispatchGroup?
            let workerThread: WorkerThreadRef?
            let generation: UInt64?
            let emitStoppedImmediately: Bool
            let stoppedToken: UInt64?
        }

        let transition: StopTransition = state.withLock { shared in
            shared.pendingRestart = false
            switch shared.phase {
            case .stopped:
                return StopTransition(
                    handles: nil,
                    exitGroup: nil,
                    workerThread: nil,
                    generation: nil,
                    emitStoppedImmediately: false,
                    stoppedToken: nil
                )

            case let .starting(gen, group):
                let edges = shared.router.resetAllTransientState()
                if !edges.isEmpty {
                    sink.enqueue(edges)
                }
                shared.phase = .stopping(
                    generation: gen,
                    exitGroup: group,
                    workerThread: nil,
                    emitStoppedOnExit: true
                )
                return StopTransition(
                    handles: nil,
                    exitGroup: group,
                    workerThread: nil,
                    generation: gen,
                    emitStoppedImmediately: false,
                    stoppedToken: nil
                )

            case let .running(gen, handles, group, thread):
                let edges = shared.router.resetAllTransientState()
                if !edges.isEmpty {
                    sink.enqueue(edges)
                }
                shared.phase = .stopping(
                    generation: gen,
                    exitGroup: group,
                    workerThread: thread,
                    emitStoppedOnExit: true
                )
                return StopTransition(
                    handles: handles,
                    exitGroup: group,
                    workerThread: thread,
                    generation: gen,
                    emitStoppedImmediately: false,
                    stoppedToken: nil
                )

            case let .stopping(gen, group, thread, _):
                return StopTransition(
                    handles: nil,
                    exitGroup: group,
                    workerThread: thread,
                    generation: gen,
                    emitStoppedImmediately: false,
                    stoppedToken: nil
                )
            }
        }

        if let generation = transition.generation {
            Self.logger.info("Tap stopping (generation: \(generation, privacy: .public))")
        }

        // Cross-thread stop uses only documented thread-safe primitives.
        // The worker thread's own `defer` exclusively tears down the source and mach port.
        transition.handles?.requestStop()

        if waitForExit {
            var didExit = true
            if let exitGroup = transition.exitGroup {
                if let workerThread = transition.workerThread, pthread_equal(pthread_self(), workerThread.raw) != 0 {
                    Self.logger.warning("Tap stop(waitForExit: true) invoked on tap worker thread; skipping exit group wait")
                    didExit = false
                } else if exitGroup.wait(timeout: .now() + .milliseconds(500)) == .timedOut {
                    Self.logger.warning("Timed out waiting 500 ms for event tap thread exit")
                    didExit = false
                }
            }
            sink.flushSync([])
            if didExit, let token = transition.stoppedToken {
                onStatusChange(.stopped, token)
            }
        }
    }

    // MARK: - Test-Seam Helpers

    @discardableResult
    func simulateMouseEvent(
        generation: UInt64,
        buttonNumber: Int64,
        isDown: Bool,
        userData: Int64 = 0,
        physicalModifiers: ModifierFlags = []
    ) -> Bool {
        processMouseEvent(
            generation: generation,
            buttonNumber: buttonNumber,
            isDown: isDown,
            userData: userData,
            physicalModifiers: physicalModifiers
        )
    }

    func simulateTapDisabled(generation: UInt64) {
        handleTapDisabled(generation: generation)
    }

    // MARK: - Worker Lifecycle Internals

    private static func runTapThread(context: TapWorkerContext) {
        var createdMachPort: CFMachPort?
        var createdRunLoopSource: CFRunLoopSource?
        var createdRunLoop: CFRunLoop?

        defer {
            if let runLoop = createdRunLoop, let source = createdRunLoopSource {
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
                CFRunLoopSourceInvalidate(source)
            } else if let source = createdRunLoopSource {
                CFRunLoopSourceInvalidate(source)
            }
            if let port = createdMachPort {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            context.engine.completeWorkerCleanup(generation: context.generation)
            // Ensure any release edges enqueued during shutdown/revocation are flushed
            // once the worker has exited its run loop.
            context.engine.sink.flushSync([])
            context.signalExitOnce()
        }

        let userInfo = Unmanaged.passUnretained(context).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let ctx = Unmanaged<TapWorkerContext>.fromOpaque(userInfo).takeUnretainedValue()
            return ctx.engine.handleTapEvent(context: ctx, type: type, event: event)
        }

        guard let machPort = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: minimalEventMask,
            callback: callback,
            userInfo: userInfo
        ) else {
            let status: TapHealthStatus = context.engine.trustCheck()
                ? .failed(String(localized: "CGEventTap konnte nicht erstellt werden."))
                : .permissionDenied
            Self.logger.error("CGEvent.tapCreate(.cgSessionEventTap) failed (generation: \(context.generation, privacy: .public))")
            context.engine.failWorkerStartup(context: context, status: status)
            return
        }
        createdMachPort = machPort

        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, machPort, 0) else {
            Self.logger.error("CFMachPortCreateRunLoopSource failed (generation: \(context.generation, privacy: .public))")
            context.engine.failWorkerStartup(
                context: context,
                status: .failed(String(localized: "RunLoop-Source konnte nicht erstellt werden."))
            )
            return
        }
        createdRunLoopSource = runLoopSource

        guard let currentRunLoop = CFRunLoopGetCurrent() else {
            Self.logger.error("CFRunLoopGetCurrent failed (generation: \(context.generation, privacy: .public))")
            context.engine.failWorkerStartup(
                context: context,
                status: .failed(String(localized: "RunLoop konnte nicht ermittelt werden."))
            )
            return
        }
        createdRunLoop = currentRunLoop

        // Register the source before transitioning to `.running` so a concurrent
        // `requestStop()` always wakes or stops the run loop cleanly.
        CFRunLoopAddSource(currentRunLoop, runLoopSource, .commonModes)

        let handles = LiveTapPortControl(
            machPort: machPort,
            runLoopSource: runLoopSource,
            runLoop: currentRunLoop
        )

        guard context.activate(handles: handles) else {
            return
        }

        let shouldRunLoop: Bool = context.engine.state.withLock { shared in
            if case let .running(activeGen, _, _, _) = shared.phase {
                return activeGen == context.generation
            }
            return false
        }

        if shouldRunLoop {
            CFRunLoopRun()
        }
    }

    fileprivate func activateWorker(
        context: TapWorkerContext,
        handles: any TapPortControl,
        workerThread: WorkerThreadRef?
    ) -> Bool {
        let token: UInt64? = state.withLock { shared in
            guard case let .starting(gen, group) = shared.phase, gen == context.generation else {
                return nil
            }
            shared.phase = .running(
                generation: gen,
                handles: handles,
                exitGroup: group,
                workerThread: workerThread
            )
            shared.statusToken &+= 1
            return shared.statusToken
        }

        guard let token else {
            return false
        }

        handles.enable()
        Self.logger.info("Tap running (generation: \(context.generation, privacy: .public))")
        onStatusChange(.running, token)
        return true
    }

    fileprivate func failWorkerStartup(context: TapWorkerContext, status: TapHealthStatus) {
        enum FailureAction {
            case none
            case emit(status: TapHealthStatus, token: UInt64)
            case restart(TapWorkerContext)
        }

        let action: FailureAction = state.withLock { shared in
            guard case let .starting(gen, _) = shared.phase, gen == context.generation else {
                return .none
            }
            let edges = shared.router.resetAllTransientState()
            if !edges.isEmpty {
                sink.enqueue(edges)
            }
            if shared.pendingRestart {
                shared.pendingRestart = false
                shared.generation &+= 1
                let newGen = shared.generation
                shared.rearmTimestamps.removeAll()
                let exitGroup = DispatchGroup()
                exitGroup.enter()
                shared.phase = .starting(generation: newGen, exitGroup: exitGroup)
                return .restart(TapWorkerContext(generation: newGen, engine: self, exitGroup: exitGroup))
            }
            shared.phase = .stopped
            shared.statusToken &+= 1
            return .emit(status: status, token: shared.statusToken)
        }

        switch action {
        case .none:
            break
        case let .emit(finalStatus, token):
            onStatusChange(finalStatus, token)
        case let .restart(nextContext):
            launchWorker(context: nextContext)
        }
    }

    fileprivate func completeWorkerCleanup(generation: UInt64) {
        enum CleanupAction {
            case none
            case emitStopped(token: UInt64)
            case restart(TapWorkerContext)
        }

        let action: CleanupAction = state.withLock { shared in
            let matchesGeneration: Bool
            let emitStoppedOnExit: Bool
            switch shared.phase {
            case let .starting(gen, _):
                matchesGeneration = (gen == generation)
                emitStoppedOnExit = false
            case let .running(gen, _, _, _):
                matchesGeneration = (gen == generation)
                emitStoppedOnExit = false
            case let .stopping(gen, _, _, emitStopped):
                matchesGeneration = (gen == generation)
                emitStoppedOnExit = emitStopped
            case .stopped:
                matchesGeneration = false
                emitStoppedOnExit = false
            }

            guard matchesGeneration else { return .none }
            let edges = shared.router.resetAllTransientState()
            if !edges.isEmpty {
                sink.enqueue(edges)
            }
            if shared.pendingRestart {
                shared.pendingRestart = false
                shared.generation &+= 1
                let newGen = shared.generation
                shared.rearmTimestamps.removeAll()
                let exitGroup = DispatchGroup()
                exitGroup.enter()
                shared.phase = .starting(generation: newGen, exitGroup: exitGroup)
                return .restart(TapWorkerContext(generation: newGen, engine: self, exitGroup: exitGroup))
            }
            shared.phase = .stopped
            if emitStoppedOnExit {
                shared.statusToken &+= 1
                return .emitStopped(token: shared.statusToken)
            }
            return .none
        }

        switch action {
        case .none:
            break
        case let .emitStopped(token):
            onStatusChange(.stopped, token)
        case let .restart(nextContext):
            if trustCheck() {
                launchWorker(context: nextContext)
            } else {
                failWorkerStartup(context: nextContext, status: .permissionDenied)
            }
        }
    }

    private func handleTapEvent(
        context: TapWorkerContext,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(generation: context.generation)
            return Unmanaged.passUnretained(event)
        }

        guard type == .otherMouseDown || type == .otherMouseUp else {
            return Unmanaged.passUnretained(event)
        }

        let isDown = (type == .otherMouseDown)
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let physicalModifiers = ModifierFlags(cgFlags: event.flags)

        let suppressOriginal = processMouseEvent(
            generation: context.generation,
            buttonNumber: buttonNumber,
            isDown: isDown,
            userData: userData,
            physicalModifiers: physicalModifiers
        )

        return suppressOriginal ? nil : Unmanaged.passUnretained(event)
    }

    private func processMouseEvent(
        generation: UInt64,
        buttonNumber: Int64,
        isDown: Bool,
        userData: Int64,
        physicalModifiers: ModifierFlags
    ) -> Bool {
        let outcome: RoutingOutcome? = state.withLock { shared in
            guard case let .running(activeGen, _, _, _) = shared.phase,
                  activeGen == generation
            else {
                return nil
            }
            let result = shared.router.handleMouseButton(
                buttonNumber: buttonNumber,
                isDown: isDown,
                userData: userData,
                physicalModifiers: physicalModifiers
            )
            if !result.edges.isEmpty {
                sink.enqueue(result.edges)
            }
            return result
        }

        guard let outcome else {
            return false
        }

        if let observed = outcome.observedSideButton {
            onLiveButtonEvent(observed.button, observed.isDown)
        }

        return outcome.suppressOriginal
    }

    private func handleTapDisabled(generation: UInt64) {
        enum DisabledAction {
            case ignore
            case stop(handles: any TapPortControl, status: TapHealthStatus, token: UInt64)
            case rearm(handles: any TapPortControl, token: UInt64)
        }

        let now = Date()
        let action: DisabledAction = state.withLock { shared in
            guard case let .running(gen, handles, group, thread) = shared.phase,
                  gen == generation
            else {
                return .ignore
            }

            let edges = shared.router.resetAllTransientState()
            if !edges.isEmpty {
                sink.enqueue(edges)
            }

            guard trustCheck() else {
                shared.pendingRestart = false
                shared.phase = .stopping(
                    generation: gen,
                    exitGroup: group,
                    workerThread: thread,
                    emitStoppedOnExit: false
                )
                shared.statusToken &+= 1
                return .stop(handles: handles, status: .permissionDenied, token: shared.statusToken)
            }

            shared.rearmTimestamps.removeAll { now.timeIntervalSince($0) > rearmWindowSeconds }
            guard shared.rearmTimestamps.count < maxRearmsInWindow else {
                shared.pendingRestart = false
                shared.phase = .stopping(
                    generation: gen,
                    exitGroup: group,
                    workerThread: thread,
                    emitStoppedOnExit: false
                )
                shared.statusToken &+= 1
                return .stop(handles: handles, status: .rearmBudgetExceeded, token: shared.statusToken)
            }

            shared.rearmTimestamps.append(now)
            shared.statusToken &+= 1
            return .rearm(handles: handles, token: shared.statusToken)
        }

        switch action {
        case .ignore:
            return

        case let .stop(handles, status, token):
            switch status {
            case .permissionDenied:
                Self.logger.warning("Tap disabled and accessibility permission revoked (generation: \(generation, privacy: .public))")
            case .rearmBudgetExceeded:
                Self.logger.error("Tap re-arm budget exceeded; entering protection mode (generation: \(generation, privacy: .public))")
            default:
                break
            }
            // Safe to perform worker-thread teardown here (or cross-thread requestStop in tests).
            handles.requestStop()
            onStatusChange(status, token)

        case let .rearm(handles, token):
            Self.logger.warning("Tap disabled by system; re-arming (generation: \(generation, privacy: .public))")
            handles.enable()
            onStatusChange(.running, token)
        }
    }
}
