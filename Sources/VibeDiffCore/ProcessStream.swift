import Foundation
import os

/// Runs a program whose output is read while it arrives, and ends it as soon as nobody needs the rest.
final class ProcessStream: Sendable {
    private enum Phase { case notRunning, running, cancelled }

    private let process: Process
    private let phase = OSAllocatedUnfairLock(initialState: Phase.notRunning)

    private init(_ process: Process) { self.process = process }

    /// `take` gets every piece of output and returns false once it has enough; the program is then ended, `status` is nil and `errors` empty.
    /// Cancelling the task ends the program too. Either way it is gone when this returns or throws.
    static func run<State: Sendable>(_ process: Process, into initial: State, launch: @escaping @Sendable (Process) throws -> Void = { try $0.run() },
                                     take: @escaping @Sendable (inout State, Data) -> Bool)
        async throws -> (state: State, status: Int32?, errors: Data) {
        let stream = ProcessStream(process)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try stream.read(into: initial, launch, take) })
                }
            }
        } onCancel: {
            stream.cancel()
        }
    }

    private func cancel() {
        phase.withLock { phase in
            if phase == .running, process.isRunning { process.terminate() }
            phase = .cancelled
        }
    }

    private func read<State>(into initial: State, _ launch: @Sendable (Process) throws -> Void, _ take: (inout State, Data) -> Bool) throws -> (state: State, status: Int32?, errors: Data) {
        let output = Pipe.closedOnExec()
        let errors = Pipe.closedOnExec()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        if phase.withLock({ $0 == .cancelled }) { throw CancellationError() }
        // Not under the lock: a cancel from the main thread must not wait for the launch.
        try launch(process)
        phase.withLock { phase in
            // Cancelled during the launch: only now is there something to end.
            if phase == .cancelled { process.terminate() } else { phase = .running }
        }

        nonisolated(unsafe) var errorData = Data()
        let group = DispatchGroup()
        group.enter()
        let errorHandle = errors.fileHandleForReading
        DispatchQueue.global().async {
            errorData = errorHandle.readDataToEndOfFile()
            group.leave()
        }

        var state = initial
        var hasEnough = false
        let descriptor = output.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        // FileHandle would wait until a whole piece is there.
        while !hasEnough {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            hasEnough = !take(&state, Data(buffer[..<count]))
        }
        // With enough read, stderr is not waited for: a process the program left behind may hold it open.
        if hasEnough { process.terminate() } else { group.wait() }
        process.waitUntilExit()
        if phase.withLock({ $0 == .cancelled }) { throw CancellationError() }
        return (state, hasEnough ? nil : process.terminationStatus, hasEnough ? Data() : errorData)
    }
}
