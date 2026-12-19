import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) struct PrivatePipeTests {
    @Test func bothEndsCloseOnExec() {
        let pipe = Pipe.closedOnExec()
        for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            #expect(fcntl(handle.fileDescriptor, F_GETFD) & FD_CLOEXEC != 0)
        }
    }

    /// As SwiftTerm starts a shell: the child gets every descriptor that is not closed on exec.
    @Test func anUnrelatedChildDoesNotKeepThePipeOpen() throws {
        let pipe = Pipe.closedOnExec()
        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("3"), nil]
        defer { arguments.forEach { free($0) } }
        try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, &arguments, nil) == 0)
        defer {
            kill(pid, SIGKILL)
            waitpid(pid, nil, 0)
        }
        try pipe.fileHandleForWriting.close()
        let start = ContinuousClock.now
        #expect(pipe.fileHandleForReading.readDataToEndOfFile().isEmpty)
        #expect(ContinuousClock.now - start < .seconds(1.5))
    }

    @Test func aProcessStillGetsItsOutputAndErrors() throws {
        let process = Process(), output = Pipe.closedOnExec(), errors = Pipe.closedOnExec()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "echo out; echo err >&2"]
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        #expect(output.fileHandleForReading.readDataToEndOfFile() == Data("out\n".utf8))
        #expect(errors.fileHandleForReading.readDataToEndOfFile() == Data("err\n".utf8))
        process.waitUntilExit()
    }
}
