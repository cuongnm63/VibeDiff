import Foundation
import os

/// One running `claude`: JSON lines in on stdin, messages out on stdout, the tail of stderr kept for the ending.
@MainActor public final class ClaudeConnection {
    public enum Ending: Equatable, Sendable { case exited(Int32), signalled(Int32) }

    public var onMessage: (IncomingMessage) -> Void = { _ in }
    /// errorTail: the last 20 lines of stderr.
    public var onEnd: (Ending, _ errorTail: String) -> Void = { _, _ in }
    /// Nil once the process has ended and been reaped.
    public private(set) var pid: pid_t?
    /// The process group claude and the commands it starts run in; kept after the ending, while they may live on.
    public private(set) var processGroup: pid_t?

    /// Only for measurements (`ChatChecks`), never set by the app: told on the reader thread about every message as its line is read.
    nonisolated let onRead = ReadHook()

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
        processGroup = child
        read(pid: child, output: stdout.read, errors: stderr.read)
    }

    public func send(_ message: OutgoingMessage) {
        do {
            input.write(try message.line())
        } catch {
            assertionFailure("could not encode \(message): \(error)")
        }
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
        posix_spawn_file_actions_addchdir_np(&actions, launch.folder.path)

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
        let tail = OSAllocatedUnfairLock(initialState: [String]())
        let keep: @Sendable (Data) -> Void = { line in
            let text = String(decoding: line, as: UTF8.self)
            tail.withLock { lines in
                lines.append(text)
                if lines.count > 20 { lines.removeFirst() }
            }
        }
        let onRead = onRead
        let deliver: @Sendable (IncomingMessage) -> Void = { [weak self] message in
            onRead(message)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onMessage(message) } }
        }
        let queue = DispatchQueue(label: "VibeDiff.ClaudeConnection.output")
        let readersDone = DispatchGroup()
        let outputReader = LineReader.start(output, queue: queue, limit: lineLimit, done: readersDone) { line in
            deliver(IncomingMessage(line: line))
        } tooLong: { start in
            deliver(.unreadable(String(decoding: start, as: UTF8.self)))
        }
        let errorReader = LineReader.start(errors, queue: queue, limit: 1 << 16, done: readersDone, line: keep, tooLong: keep)

        // The ending comes from the reaped child: a process it left behind may keep the pipes open for long.
        Thread.detachNewThread { [weak self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            if readersDone.wait(timeout: .now() + 0.5) == .timedOut {
                outputReader.cancel()
                errorReader.cancel()
                readersDone.wait()
            }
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
}

/// A closure the reader threads call. Kept out of generic containers: reading a closure through one wraps it in thunks.
final class ReadHook: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable (IncomingMessage) -> Void)?

    func set(_ action: (@Sendable (IncomingMessage) -> Void)?) {
        lock.lock()
        self.action = action
        lock.unlock()
    }

    func callAsFunction(_ message: IncomingMessage) {
        lock.lock()
        let action = action
        lock.unlock()
        action?(message)
    }
}

/// Reads a pipe as it fills, without blocking a thread, and splits it at "\n".
private final class LineReader: @unchecked Sendable {
    private let limit: Int
    private var pending = Data()
    private var skipping = false
    private var buffer = [UInt8](repeating: 0, count: 1 << 16)

    private init(limit: Int) {
        self.limit = limit
    }

    /// Empty lines are skipped; a line over `limit` bytes is dropped and only its start passed on. Cancelling closes the descriptor.
    static func start(_ descriptor: Int32, queue: DispatchQueue, limit: Int, done: DispatchGroup,
                      line: @escaping @Sendable (Data) -> Void, tooLong: @escaping @Sendable (Data) -> Void) -> DispatchSourceRead {
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let reader = LineReader(limit: limit)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [unowned source] in
            let count = reader.buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                reader.add(reader.buffer[..<count], line: line, tooLong: tooLong)
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                source.cancel()
            }
        }
        source.setCancelHandler {
            if !reader.skipping, !reader.pending.isEmpty { line(reader.pending) }
            close(descriptor)
            done.leave()
        }
        done.enter()
        source.resume()
        return source
    }

    private func add(_ bytes: ArraySlice<UInt8>, line: (Data) -> Void, tooLong: (Data) -> Void) {
        var chunk = bytes
        while let newline = chunk.firstIndex(of: 0x0A) {
            append(chunk[..<newline], tooLong: tooLong)
            if !skipping, !pending.isEmpty { line(pending) }
            pending = Data()
            skipping = false
            chunk = chunk[(newline + 1)...]
        }
        append(chunk, tooLong: tooLong)
    }

    private func append(_ bytes: ArraySlice<UInt8>, tooLong: (Data) -> Void) {
        guard !skipping else { return }
        pending.append(contentsOf: bytes)
        if pending.count > limit {
            tooLong(pending.prefix(200))
            pending = Data()
            skipping = true
        }
    }
}

/// The write end of claude's stdin, used only on one serial queue so lines are written whole and in order.
private final class Input: @unchecked Sendable {
    private let queue = DispatchQueue(label: "VibeDiff.ClaudeConnection.input")
    private var descriptor: Int32 = -1

    // Dropping the connection gives claude end of input.
    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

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
