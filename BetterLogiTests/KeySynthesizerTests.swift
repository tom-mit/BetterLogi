import CoreGraphics
import Dispatch
import Foundation
import os
import Testing
@testable import BetterLogi

private nonisolated final class RecordingKeyEventPoster: KeyEventPosting, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [KeyStrokeEdge]())
    private let delayPerPost: TimeInterval

    init(delayPerPost: TimeInterval = 0) {
        self.delayPerPost = delayPerPost
    }

    func post(_ edge: KeyStrokeEdge) {
        if delayPerPost > 0 {
            Thread.sleep(forTimeInterval: delayPerPost)
        }
        state.withLock { recorded in
            recorded.append(edge)
        }
    }

    var postedEdges: [KeyStrokeEdge] {
        state.withLock { $0 }
    }
}

@Suite("KeySynthesizer")
nonisolated struct KeySynthesizerTests {
    @Test("enqueue posts edges in strict FIFO order and flushSync drains prior batches")
    func fifoOrderingAndFlushSyncDrain() {
        let poster = RecordingKeyEventPoster(delayPerPost: 0.01)
        let synthesizer = KeySynthesizer(poster: poster)

        let e1 = KeyStrokeEdge(keyCode: 0x37, isDown: true, flags: .maskCommand)
        let e2 = KeyStrokeEdge(keyCode: 15, isDown: true, flags: .maskCommand)
        let e3 = KeyStrokeEdge(keyCode: 15, isDown: false, flags: .maskCommand)
        let e4 = KeyStrokeEdge(keyCode: 0x37, isDown: false, flags: [])

        synthesizer.enqueue([])
        synthesizer.enqueue([e1, e2])
        synthesizer.enqueue([e3])
        synthesizer.flushSync([e4])

        #expect(poster.postedEdges == [e1, e2, e3, e4])
    }

    @Test("flushSync with empty edges still acts as synchronous barrier for prior enqueued edges")
    func flushSyncEmptyBarrier() {
        let poster = RecordingKeyEventPoster(delayPerPost: 0.015)
        let synthesizer = KeySynthesizer(poster: poster)

        let edges = [
            KeyStrokeEdge(keyCode: 15, isDown: true, flags: []),
            KeyStrokeEdge(keyCode: 15, isDown: false, flags: []),
        ]
        synthesizer.enqueue(edges)
        synthesizer.flushSync([])

        #expect(poster.postedEdges == edges)
    }

    @Test("L5: re-entrant flushSync from inside poster.post executes inline instead of deadlocking")
    func reentrantFlushSyncDoesNotDeadlock() {
        final class ReentrantPoster: KeyEventPosting, @unchecked Sendable {
            weak var synthesizer: KeySynthesizer?
            private let state = OSAllocatedUnfairLock(initialState: (didFlush: false, edges: [KeyStrokeEdge]()))

            func post(_ edge: KeyStrokeEdge) {
                let shouldTrigger = state.withLock { current -> Bool in
                    current.edges.append(edge)
                    if !current.didFlush {
                        current.didFlush = true
                        return true
                    }
                    return false
                }
                if shouldTrigger {
                    synthesizer?.flushSync([KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])])
                }
            }

            var postedEdges: [KeyStrokeEdge] {
                state.withLock { $0.edges }
            }
        }

        let poster = ReentrantPoster()
        let synthesizer = KeySynthesizer(poster: poster)
        poster.synthesizer = synthesizer

        let down = KeyStrokeEdge(keyCode: 15, isDown: true, flags: [])
        let up = KeyStrokeEdge(keyCode: 15, isDown: false, flags: [])
        synthesizer.enqueue([down])
        synthesizer.flushSync([])

        #expect(poster.postedEdges == [down, up])
    }
}
