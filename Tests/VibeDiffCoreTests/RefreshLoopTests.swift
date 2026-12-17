import Testing
@testable import VibeDiffCore

/// Lets a test hold `work` open and wait until it has started.
private actor Gate {
    private(set) var started = 0
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        started += 1
        if !open { await withCheckedContinuation { waiters.append($0) } }
    }

    func release() {
        open = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

private func waitUntil(_ condition: () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@Suite struct RefreshLoopTests {
    @Test func coalescesRequests() async {
        let gate = Gate()
        let loop = RefreshLoop { await gate.pass() }
        await loop.request()
        await waitUntil { await gate.started == 1 }
        for _ in 0..<100 { await loop.request() }
        await gate.release()
        await waitUntil { await gate.started == 2 }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await gate.started == 2)
    }

    @Test func runsAgainWhenIdle() async {
        let gate = Gate()
        await gate.release()
        let loop = RefreshLoop { await gate.pass() }
        await loop.request()
        await waitUntil { await gate.started == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        await loop.request()
        await waitUntil { await gate.started == 2 }
        #expect(await gate.started == 2)
    }

    @Test func requestDuringRunNeverGetsLost() async {
        let gate = Gate()
        let loop = RefreshLoop { await gate.pass() }
        await loop.request()
        await waitUntil { await gate.started == 1 }
        await loop.request()
        await gate.release()
        await waitUntil { await gate.started == 2 }
        #expect(await gate.started == 2)
    }

    @Test func requestReturnsWhileWorkIsRunning() async {
        let gate = Gate()
        let loop = RefreshLoop { await gate.pass() }
        await loop.request()
        await waitUntil { await gate.started == 1 }
        await loop.request()
        await gate.release()
    }
}
