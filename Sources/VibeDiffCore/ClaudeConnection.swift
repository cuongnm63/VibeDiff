import Foundation
import os

/// One running `claude`: JSON lines in on stdin, messages out on stdout, the tail of stderr kept for the ending.
@MainActor public final class ClaudeConnection {
    public enum Ending: Equatable, Sendable { case exited(Int32), signalled(Int32) }

    public var onMessage: (IncomingMessage) -> Void = { _ in }
    /// errorTail: the last 20 lines of stderr.
    public var onEnd: (Ending, _ errorTail: String) -> Void = { _, _ in }
    public private(set) var pid: pid_t?

    /// A longer line on stdout is dropped and reported as `.unreadable`.
    var lineLimit = 32 << 20

    private let launch: ClaudeLaunch
    private let input = Input()
    private var requestCount = 0
    private var started = false

    public init(_ launch: ClaudeLaunch) {
        self.launch = launch
    }

    /// Throws a `POSIXError` with the system's reason when the process cannot be started.
    public func start() throws {
        precondition(!started, "a connection starts once")
        started = true
        let stdin = try Self.makePipe()
        let stdout: (read: Int32, write: Int32), stderr: (read: Int32, write: Int32)
        do {
            stdout = try Self.makePipe()
            do { stderr = try Self.makePipe() } catch {
                [stdout.read, stdout.write].forEach { close($0) }
                throw error
            }
        } catch {
            [stdin.read, stdin.write].forEach { close($0) }
            throw error
        }
        let child: pid_t
        do {
            child = try spawn(stdin: stdin.read, stdout: stdout.write, stderr: stderr.write)
        } catch {
            [stdin.read, stdin.write, stdout.read, stdout.write, stderr.read, stderr.write].forEach { close($0) }
            throw error
        }
        [stdin.read, stdout.write, stderr.write].forEach { close($0) }
        // A write after claude has gone fails with EPIPE instead of killing the app.
        _ = fcntl(stdin.write, F_SETNOSIGPIPE, 1)
        input.open(stdin.write)
        pid = child
        read(pid: child, output: stdout.read, errors: stderr.read)
    }

    public func send(_ message: OutgoingMessage) {
        guard let line = try? message.line() else { return }
        input.write(line)
    }

    /// Writes the request with the next id, "req_1", "req_2", ..., and returns that id.
    public func request(_ request: ControlRequest) -> String {
        requestCount += 1
        let id = "req_\(requestCount)"
        send(.request(id: id, request))
        return id
    }

    public func closeInput() {
        input.close()
    }

    private func spawn(stdin: Int32, stdout: Int32, stderr: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr, 2)
        posix_spawn_file_actions_addchdir(&actions, launch.folder.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group, so closing a window can end claude and everything it started.
        posix_spawnattr_setpgroup(&attributes, 0)
        var noSignals = sigset_t(), allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        sigdelset(&allSignals, SIGKILL)
        sigdelset(&allSignals, SIGSTOP)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let argv = ([launch.executable.path] + launch.arguments).map { strdup($0) } + [nil]
        let envp = launch.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, launch.executable.path, &actions, &attributes, argv, envp)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        return child
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Kept out of processes other code in the app starts meanwhile, such as the terminal's shell.
        ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        return (ends[0], ends[1])
    }

    private func read(pid: pid_t, output: Int32, errors: Int32) {
        let limit = lineLimit
        let tail = OSAllocatedUnfairLock(initialState: [String]())
        let errorsDone = DispatchGroup()
        errorsDone.enter()
        Thread.detachNewThread {
            let keep: (Data) -> Void = { line in
                let text = String(decoding: line, as: UTF8.self)
                tail.withLock { lines in
                    lines.append(text)
                    if lines.count > 20 { lines.removeFirst() }
                }
            }
            Self.readLines(from: errors, limit: 1 << 16, line: keep, tooLong: keep)
            close(errors)
            errorsDone.leave()
        }
        Thread.detachNewThread { [weak self] in
            Self.readLines(from: output, limit: limit) { line in
                let message = IncomingMessage(line: line)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onMessage(message) } }
            } tooLong: { prefix in
                let message = IncomingMessage.unreadable(String(decoding: prefix, as: UTF8.self))
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onMessage(message) } }
            }
            close(output)
            errorsDone.wait()
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            let signal = status & 0x7f
            let ending: Ending = signal == 0 ? .exited((status >> 8) & 0xff) : .signalled(signal)
            let errorTail = tail.withLock { $0.joined(separator: "\n") }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pid = nil
                    self.closeInput()
                    self.onEnd(ending, errorTail)
                }
            }
        }
    }

    /// Splits at "\n" until end of file; empty lines are skipped, a line over `limit` bytes is dropped and only its start passed on.
    private nonisolated static func readLines(from descriptor: Int32, limit: Int, line: (Data) -> Void, tooLong: (Data) -> Void) {
        var pending = Data()
        var skipping = false
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        func add(_ bytes: ArraySlice<UInt8>) {
            guard !skipping else { return }
            pending.append(contentsOf: bytes)
            if pending.count > limit {
                tooLong(pending.prefix(200))
                pending = Data()
                skipping = true
            }
        }
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            var chunk = buffer[..<count]
            while let newline = chunk.firstIndex(of: 0x0A) {
                add(chunk[..<newline])
                if !skipping, !pending.isEmpty { line(pending) }
                pending = Data()
                skipping = false
                chunk = chunk[(newline + 1)...]
            }
            add(chunk)
        }
        if !skipping, !pending.isEmpty { line(pending) }
    }
}

/// The write end of claude's stdin, used only on one serial queue so lines are written whole and in order.
private final class Input: @unchecked Sendable {
    private let queue = DispatchQueue(label: "VibeDiff.ClaudeConnection.input")
    private var descriptor: Int32 = -1

    func open(_ descriptor: Int32) {
        queue.async { self.descriptor = descriptor }
    }

    func write(_ data: Data) {
        queue.async {
            guard self.descriptor >= 0 else { return }
            let written = data.withUnsafeBytes { bytes -> Bool in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(self.descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0, errno == EINTR { continue }
                    if count <= 0 { return false }
                    offset += count
                }
                return true
            }
            if !written { self.closeNow() }
        }
    }

    func close() {
        queue.async { self.closeNow() }
    }

    private func closeNow() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }
}
