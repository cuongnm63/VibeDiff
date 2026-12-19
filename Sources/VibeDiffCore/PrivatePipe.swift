import Foundation

extension Pipe {
    /// A shell started meanwhile by `forkpty` would otherwise hold the pipe open, and reading to its end would wait for that shell.
    static func closedOnExec() -> Pipe {
        let pipe = Pipe()
        for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        return pipe
    }
}
