import CoreGraphics
import Dispatch
import Foundation
import os
import Testing
@testable import BetterLogi

private nonisolated final class RecordingKeyEdgeSink: KeyEdgeSink, Sendable {
    enum Operation: Equatable, Sendable {
        case enqueue([KeyStrokeEdge])
        case flushSync([KeyStrokeEdge])
    }

    private let state = OSAllocatedUnfairLock(initialState: [Operation]())

    func enqueue(_ edges: [KeyStrokeEdge]) {
        state.withLock { $0.append(.enqueue(edges)) }
    }

    func flushSync(_ edges: [KeyStrokeEdge]) {
        state.withLock { $0.append(.flushSync(edges)) }
    }

    var operations: [Operation] {
        state.withLock { $0 }
    }

    var allEnqueuedEdges: [KeyStrokeEdge] {
        state.withLock { ops in
            ops.flatMap { op in
                switch op {
                case let .enqueue(edges), let .flushSync(edges):
                    return edges
                }
            }
        }
    }
}

private nonisolated final class MockTapPortControl: TapPortControl, Sendable {
    struct Snapshot: Equatable, Sendable {
        var enableCount: Int = 0
        var requestStopCount: Int = 0
        var disableAndInvalidateCount: Int = 0
        var stopRunLoopCount: Int = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    func enable() {
        state.withLock { $0.enableCount += 1 }
    }

    func requestStop() {
        state.withLock { $0.requestStopCount += 1 }
    }

    func disableAndInvalidate() {
        state.withLock { $0.disableAndInvalidateCount += 1 }
    }

    func stopRunLoop() {
        state.withLock { $0.stopRunLoopCount += 1 }
    }

    var snapshot: Snapshot {
        state.withLock { $0 }
    }
}

@Suite("MouseTapEngine")
nonisolated struct MouseTapEngineTests {
    private let keyR = KeyCombo(keyCode: 15, modifiers: [], displayLabel: "R")
    private let keyT = KeyCombo(keyCode: 17, modifiers: [], displayLabel: "T")

    @Test("Single-flight start is idempotent and stop(waitForExit: true) during .starting cleans up cleanly")
    func singleFlightStartAndStopDuringStarting() {
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())
        let statusHistory = OSAllocatedUnfairLock(initialState: [(TapHealthStatus, UInt64)]())
        let liveEvents = OSAllocatedUnfairLock(initialState: [(SideButton, Bool)]())

        let engine = MouseTapEngine(
            initialConfig: AppConfig(isEnabled: true),
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { button, isDown in
                liveEvents.withLock { $0.append((button, isDown)) }
            },
            onStatusChange: { status, token in
                statusHistory.withLock { $0.append((status, token)) }
            }
        )

        // Multiple start() calls while .starting only launch one worker.
        engine.start()
        engine.start()
        let contextsAfterStart = launchedContexts.withLock { $0 }
        #expect(contextsAfterStart.count == 1)
        let ctx1 = contextsAfterStart[0]
        #expect(ctx1.generation == 1)

        // stop(waitForExit: true) while .starting waits for ctx1.finish() and flushes sink.
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(25)) {
            ctx1.finish()
        }
        engine.stop(waitForExit: true)

        // Late activate() from a stopped generation is rejected.
        let lateHandles = MockTapPortControl()
        #expect(ctx1.activate(handles: lateHandles) == false)
        #expect(lateHandles.snapshot.enableCount == 0)

        let statuses = statusHistory.withLock { $0 }
        #expect(statuses.map(\.0) == [.stopped])
        #expect(sink.operations.contains(.flushSync([])))

        // Subsequent start() creates generation 2; extra start() while .running is a no-op.
        engine.start()
        let contextsAfterRestart = launchedContexts.withLock { $0 }
        #expect(contextsAfterRestart.count == 2)
        let ctx2 = contextsAfterRestart[1]
        #expect(ctx2.generation == 2)

        let activeHandles = MockTapPortControl()
        #expect(ctx2.activate(handles: activeHandles) == true)
        engine.start()
        #expect(launchedContexts.withLock { $0.count } == 2)
        #expect(activeHandles.snapshot.enableCount == 1)

        ctx2.finish()
        engine.stop(waitForExit: true)
    }

    @Test("Stale generation events and tapDisabled callbacks are dropped")
    func staleGenerationEventsDropped() {
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())
        let statusHistory = OSAllocatedUnfairLock(initialState: [(TapHealthStatus, UInt64)]())
        let liveEvents = OSAllocatedUnfairLock(initialState: [(SideButton, Bool)]())

        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .passthrough
            )
        )
        let engine = MouseTapEngine(
            initialConfig: config,
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { button, isDown in
                liveEvents.withLock { $0.append((button, isDown)) }
            },
            onStatusChange: { status, token in
                statusHistory.withLock { $0.append((status, token)) }
            }
        )

        engine.start()
        let ctx1 = launchedContexts.withLock { $0[0] }
        let handles1 = MockTapPortControl()
        #expect(ctx1.activate(handles: handles1) == true)

        ctx1.finish()
        engine.stop(waitForExit: true)

        engine.start()
        let ctx2 = launchedContexts.withLock { $0[1] }
        let handles2 = MockTapPortControl()
        #expect(ctx2.activate(handles: handles2) == true)

        // Stale generation 1 must neither route events nor re-enable handles.
        let staleSuppressed = engine.simulateMouseEvent(generation: ctx1.generation, buttonNumber: 3, isDown: true)
        #expect(staleSuppressed == false)
        engine.simulateTapDisabled(generation: ctx1.generation)
        #expect(handles1.snapshot.enableCount == 1)
        #expect(sink.allEnqueuedEdges.isEmpty)
        #expect(liveEvents.withLock { $0.isEmpty })

        // Aktive Generation 2 funktioniert normal.
        let activeSuppressed = engine.simulateMouseEvent(generation: ctx2.generation, buttonNumber: 3, isDown: true)
        #expect(activeSuppressed == true)
        #expect(sink.allEnqueuedEdges == [KeyStrokeEdge(keyCode: 15, isDown: true, flags: [])])
        #expect(liveEvents.withLock { $0.count == 1 && $0[0] == (.back, true) })

        let tokens = statusHistory.withLock { $0.map(\.1) }
        #expect(tokens == tokens.sorted())
        #expect(Set(tokens).count == tokens.count)

        ctx2.finish()
        engine.stop(waitForExit: true)
    }

    @Test("Lock and FIFO sink preserve exact interleaving across events, updateActiveApp, and updateConfig")
    func interleavingAndConcurrentFIFOOrdering() {
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())

        let initialConfig = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .keyCombo(keyT, mode: .hold)
            )
        )
        let appA = ActiveAppIdentity(bundleIdentifier: "com.example.A", executableName: "AppA", localizedName: "App A", bundlePath: nil)
        let appB = ActiveAppIdentity(bundleIdentifier: "com.example.B", executableName: "AppB", localizedName: "App B", bundlePath: nil)

        let engine = MouseTapEngine(
            initialConfig: initialConfig,
            initialActiveApp: appA,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { _, _ in },
            onStatusChange: { _, _ in }
        )

        engine.start()
        let ctx = launchedContexts.withLock { $0[0] }
        #expect(ctx.activate(handles: MockTapPortControl()) == true)

        // Deterministische Sequenz: Hold R -> App-Wechsel (Release R) -> Hold T -> Config-Wechsel (Release T).
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: true) == true)
        engine.updateActiveApp(appB)
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: false) == true)
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 4, isDown: true) == true)

        let updatedConfig = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(keyR, mode: .hold),
                forward: .passthrough
            )
        )
        engine.updateConfig(updatedConfig)

        #expect(sink.allEnqueuedEdges == [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
            KeyStrokeEdge(keyCode: 17, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 17, isDown: false, flags: []),
        ])

        // Concurrent stress test: all edges stay balanced with no stuck keys.
        engine.updateConfig(initialConfig)
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            switch index % 4 {
            case 0:
                _ = engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: true)
            case 1:
                _ = engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: false)
            case 2:
                engine.updateActiveApp(index % 8 == 2 ? appA : appB)
            default:
                engine.updateConfig(initialConfig)
            }
        }

        ctx.finish()
        engine.stop(waitForExit: true)

        let finalEdges = sink.allEnqueuedEdges
        let downCount = finalEdges.filter { $0.keyCode == 15 && $0.isDown }.count
        let upCount = finalEdges.filter { $0.keyCode == 15 && !$0.isDown }.count
        #expect(downCount == upCount)
    }

    @Test("Re-arm budget allows 5 rearms with transient reset and enters .rearmBudgetExceeded on 6th")
    func rearmBudgetExceeded() {
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())
        let statusHistory = OSAllocatedUnfairLock(initialState: [TapHealthStatus]())

        let engine = MouseTapEngine(
            initialConfig: AppConfig(
                isEnabled: true,
                global: GlobalBindings(back: .keyCombo(keyR, mode: .hold), forward: .passthrough)
            ),
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { _, _ in },
            onStatusChange: { status, _ in
                statusHistory.withLock { $0.append(status) }
            }
        )

        engine.start()
        let ctx = launchedContexts.withLock { $0[0] }
        let handles = MockTapPortControl()
        #expect(ctx.activate(handles: handles) == true)

        // Hold key, then trigger first tap-disabled event -> key must be released immediately.
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: true) == true)
        engine.simulateTapDisabled(generation: ctx.generation)
        #expect(sink.allEnqueuedEdges == [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
        ])

        // Verbleibende 4 erlaubte Rearms (insgesamt 5 im 10-Sekunden-Fenster).
        for _ in 0..<4 {
            engine.simulateTapDisabled(generation: ctx.generation)
        }
        #expect(handles.snapshot.enableCount == 6) // 1 initial + 5 rearms
        #expect(handles.snapshot.requestStopCount == 0)
        #expect(handles.snapshot.disableAndInvalidateCount == 0)

        // Re-hold + 6th tap-disabled event exceeds budget -> protection mode and key release.
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: true) == true)
        engine.simulateTapDisabled(generation: ctx.generation)

        #expect(handles.snapshot.requestStopCount == 1)
        #expect(handles.snapshot.disableAndInvalidateCount == 0)
        #expect(handles.snapshot.stopRunLoopCount == 0)
        #expect(statusHistory.withLock { $0.last } == .rearmBudgetExceeded)
        #expect(sink.allEnqueuedEdges == [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
        ])

        // After budget is exceeded, events are no longer intercepted.
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: true) == false)
        ctx.finish()
    }

    @Test("Permission denied aborts start and revokes running tap on tapDisabled")
    func permissionDeniedInitialAndRevoked() {
        let trusted = OSAllocatedUnfairLock(initialState: false)
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())
        let statusHistory = OSAllocatedUnfairLock(initialState: [TapHealthStatus]())

        let engine = MouseTapEngine(
            initialConfig: AppConfig(
                isEnabled: true,
                global: GlobalBindings(back: .keyCombo(keyR, mode: .hold), forward: .passthrough)
            ),
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { trusted.withLock { $0 } },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { _, _ in },
            onStatusChange: { status, _ in
                statusHistory.withLock { $0.append(status) }
            }
        )

        engine.start()
        #expect(launchedContexts.withLock { $0.isEmpty })
        #expect(statusHistory.withLock { $0 } == [.permissionDenied])

        // Grant permission, start, then revoke permission during an active hold.
        trusted.withLock { $0 = true }
        engine.start()
        let ctx = launchedContexts.withLock { $0[0] }
        let handles = MockTapPortControl()
        #expect(ctx.activate(handles: handles) == true)
        #expect(engine.simulateMouseEvent(generation: ctx.generation, buttonNumber: 3, isDown: true) == true)

        trusted.withLock { $0 = false }
        engine.simulateTapDisabled(generation: ctx.generation)

        #expect(handles.snapshot.requestStopCount == 1)
        #expect(handles.snapshot.disableAndInvalidateCount == 0)
        #expect(handles.snapshot.stopRunLoopCount == 0)
        #expect(statusHistory.withLock { $0.last } == .permissionDenied)
        #expect(sink.allEnqueuedEdges == [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
        ])
        ctx.finish()
    }

    @Test("Concurrent stop(waitForExit: true) callers all wake promptly when worker exits")
    func concurrentStopWaitForExitDoesNotTimeoutSecondWaiter() throws {
        let sink = RecordingKeyEdgeSink()
        let activated = DispatchSemaphore(value: 0)

        let engine = MouseTapEngine(
            initialConfig: AppConfig(isEnabled: true),
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                let worker = Thread {
                    _ = ctx.activate(handles: MockTapPortControl())
                    activated.signal()
                    Thread.sleep(forTimeInterval: 0.05)
                    ctx.finish()
                }
                worker.qualityOfService = .userInteractive
                worker.start()
            },
            onLiveButtonEvent: { _, _ in },
            onStatusChange: { _, _ in }
        )

        engine.start()
        #expect(activated.wait(timeout: .now() + .seconds(2)) == .success)

        let durations = OSAllocatedUnfairLock(initialState: [Duration]())
        let startGate = DispatchGroup()
        let doneGroup = DispatchGroup()
        startGate.enter()

        for _ in 0..<2 {
            doneGroup.enter()
            DispatchQueue.global().async {
                startGate.wait()
                let t0 = ContinuousClock.now
                engine.stop(waitForExit: true)
                let elapsed = ContinuousClock.now - t0
                durations.withLock { $0.append(elapsed) }
                doneGroup.leave()
            }
        }
        startGate.leave()
        #expect(doneGroup.wait(timeout: .now() + .seconds(3)) == .success)

        let measured = durations.withLock { $0 }
        let maxDuration = measured.max() ?? .zero
        #expect(maxDuration < .milliseconds(250))
    }

    @Test("M1/M2: start() during .stopping queues pendingRestart instead of launching a second worker")
    func startDuringStoppingQueuesSingleFlightRestart() {
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())
        let statusHistory = OSAllocatedUnfairLock(initialState: [TapHealthStatus]())

        let engine = MouseTapEngine(
            initialConfig: AppConfig(isEnabled: true),
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { _, _ in },
            onStatusChange: { status, _ in
                statusHistory.withLock { $0.append(status) }
            }
        )

        engine.start()
        let firstCtx = launchedContexts.withLock { $0[0] }
        let firstHandles = MockTapPortControl()
        #expect(firstCtx.activate(handles: firstHandles) == true)

        // Request non-blocking stop: worker has NOT exited yet.
        engine.stop(waitForExit: false)
        #expect(firstHandles.snapshot.requestStopCount == 1)
        #expect(firstHandles.snapshot.disableAndInvalidateCount == 0)
        #expect(firstHandles.snapshot.stopRunLoopCount == 0)

        // Calling start() while .stopping must NOT spawn a second worker yet.
        engine.start()
        #expect(launchedContexts.withLock { $0.count } == 1)

        // Once the first worker actually exits, pendingRestart launches generation 2 cleanly.
        firstCtx.finish()
        #expect(launchedContexts.withLock { $0.count } == 2)
        let secondCtx = launchedContexts.withLock { $0[1] }
        #expect(secondCtx.generation == firstCtx.generation + 1)
        #expect(secondCtx.activate(handles: MockTapPortControl()) == true)

        engine.stop(waitForExit: false)
        secondCtx.finish()
        #expect(statusHistory.withLock { $0.last } == .stopped)
    }

    @Test("M1: stop(waitForExit: true) does not emit premature .stopped on timeout")
    func stopTimeoutDoesNotEmitPrematureStopped() {
        let sink = RecordingKeyEdgeSink()
        let launchedContexts = OSAllocatedUnfairLock(initialState: [TapWorkerContext]())
        let statusHistory = OSAllocatedUnfairLock(initialState: [TapHealthStatus]())

        let engine = MouseTapEngine(
            initialConfig: AppConfig(isEnabled: true),
            initialActiveApp: nil,
            sink: sink,
            trustCheck: { true },
            tapWorkerLauncher: { ctx in
                launchedContexts.withLock { $0.append(ctx) }
            },
            onLiveButtonEvent: { _, _ in },
            onStatusChange: { status, _ in
                statusHistory.withLock { $0.append(status) }
            }
        )

        engine.start()
        let ctx = launchedContexts.withLock { $0[0] }
        #expect(ctx.activate(handles: MockTapPortControl()) == true)

        // Do NOT call ctx.finish() so stop(waitForExit: true) times out after 500 ms.
        engine.stop(waitForExit: true)
        #expect(statusHistory.withLock { $0.contains(.stopped) } == false)

        // Only when the worker actually finishes does .stopped emit.
        ctx.finish()
        #expect(statusHistory.withLock { $0.last } == .stopped)
    }
}
