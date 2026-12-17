import Foundation
import os

/// Runs a program whose output is read while it arrives, and ends it as soon as nobody needs the rest.
final class ProcessStream: Sendable {
    private enum Phase { case waiting, running, cancelled }

    private let process: Process
    private let phase = OSAllocatedUnfairLock(initialState: Phase.waiting)

    private init(_ process: Process) { self.process = process }

    /// `take` gets every piece of output and returns false once it has enough; the program is then ended and `status` is nil.
    /// Cancelling the task ends the program too. Either way it is gone when this returns or throws.
    static func run<State: Sendable>(_ process: Process, into initial: State, take: @escaping @Sendable (inout State, Data) -> Bool)
        async throws -> (state: State, status: Int32?, errors: Data) {
        let stream = ProcessStream(process)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try stream.read(into: initial, take) })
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

    private func read<State>(into initial: State, _ take: (inout State, Data) -> Bool) throws -> (state: State, status: Int32?, errors: Data) {
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try phase.withLock { phase in
            if phase == .cancelled { throw CancellationError() }
            try process.run()
            phase = .running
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
        if hasEnough { process.terminate() }
        group.wait()
        process.waitUntilExit()
        if phase.withLock({ $0 == .cancelled }) { throw CancellationError() }
        return (state, hasEnough ? nil : process.terminationStatus, errorData)
    }
}
