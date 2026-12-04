import Foundation

// 030: starting `ssh` / `sftp` (research R2, R12). Behind a protocol so the session is tested with a fake
// runner and no process (Constitution VII). Output arrives through blocking reads of the pipes (one thread
// each, ending at the pipe's end) and the end through the process's termination: no polling.

/// How a process ended.
public struct ProcessExit: Sendable, Equatable {
    public let status: Int32
    /// Its stderr, capped at `ProcessExit.stderrCap`.
    public let stderr: String
    /// Ended by a signal (a Stop) rather than by exiting.
    public let signalled: Bool

    public static let stderrCap = 64 * 1024

    public init(status: Int32, stderr: String = "", signalled: Bool = false) {
        self.status = status
        self.stderr = stderr
        self.signalled = signalled
    }
}

/// A started process.
@MainActor
public protocol RunningProcess: AnyObject {
    var pid: Int32 { get }
    /// Stop: SIGTERM, then SIGKILL if it has not ended within one second (a one-shot, only during a Stop).
    func cancel()
    /// SIGTERM only (a master's orderly end).
    func terminate()
}

/// Starts processes. Callbacks arrive on the main actor, stdout lines in order, the exit last.
@MainActor
public protocol ProcessRunner: AnyObject {
    func start(_ invocation: SSHInvocation, stdin: Data?, onStdoutLine: @escaping @MainActor (String) -> Void,
               onExit: @escaping @MainActor (ProcessExit) -> Void) -> RunningProcess
}

/// The real runner: Foundation `Process` with pipes.
@MainActor
public final class LiveProcessRunner: ProcessRunner {
    public init() {}

    public func start(_ invocation: SSHInvocation, stdin: Data?, onStdoutLine: @escaping @MainActor (String) -> Void,
                      onExit: @escaping @MainActor (ProcessExit) -> Void) -> RunningProcess {
        let process = Process()
        process.executableURL = URL(filePath: invocation.executable)
        process.arguments = invocation.arguments
        process.environment = invocation.environment
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input: Pipe? = stdin == nil ? nil : Pipe()
        process.standardInput = input ?? FileHandle.nullDevice
        let collector = OutputCollector(onLine: onStdoutLine, onExit: onExit)
        process.terminationHandler = { process in
            collector.terminated(status: process.terminationStatus,
                                 signalled: process.terminationReason == .uncaughtSignal)
        }
        let handle = LiveProcess(process: process)
        do {
            try process.run()
        } catch {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onExit(ProcessExit(status: 127, stderr: "\(error.localizedDescription)")) }
            }
            return handle
        }
        // Each pipe is read to its end by a blocking read on its own thread. `readabilityHandler` lost the end of
        // a pipe when several processes ran at once (found against a real server: a connect or a listing then never
        // finished), so the exit was never delivered.
        Self.drain(out.fileHandleForReading, into: collector.stdout)
        Self.drain(err.fileHandleForReading, into: collector.stderr)
        if let input, let stdin {
            let writer = input.fileHandleForWriting
            // A client that ends before reading its whole script makes the write fail with EPIPE instead of
            // killing this process with SIGPIPE (the app also ignores SIGPIPE; a test runner may not).
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                try? writer.write(contentsOf: stdin)
                try? writer.close()
            }
        }
        return handle
    }

    /// Reads `handle` until its end (an empty read), handing each chunk and then the empty end to `deliver`.
    private static func drain(_ handle: FileHandle, into deliver: @escaping @Sendable (Data) -> Void) {
        let thread = Thread {
            while true {
                let data = handle.availableData
                deliver(data)
                if data.isEmpty { break }
            }
            try? handle.close()
        }
        thread.name = "afm.process-output"
        thread.start()
    }
}

/// Joins stdout lines, stderr and the termination; delivers on the main queue in order, the exit only
/// after both pipes reached their end.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = Data()
    private var errorText = Data()
    private var stdoutDone = false
    private var stderrDone = false
    private var exit: (Int32, Bool)?
    private var delivered = false
    private let onLine: @MainActor (String) -> Void
    private let onExit: @MainActor (ProcessExit) -> Void

    init(onLine: @escaping @MainActor (String) -> Void, onExit: @escaping @MainActor (ProcessExit) -> Void) {
        self.onLine = onLine
        self.onExit = onExit
    }

    func stdout(_ data: Data) {
        lock.lock()
        var lines: [String] = []
        if data.isEmpty {
            stdoutDone = true
            if !partial.isEmpty { lines.append(String(decoding: partial, as: UTF8.self)) }
            partial.removeAll()
        } else {
            partial.append(data)
            while let newline = partial.firstIndex(of: 0x0A) {
                var line = partial[partial.startIndex..<newline]
                if line.last == 0x0D { line = line.dropLast() }
                lines.append(String(decoding: line, as: UTF8.self))
                partial.removeSubrange(partial.startIndex...newline)
            }
        }
        lock.unlock()
        if !lines.isEmpty {
            let deliver = onLine
            DispatchQueue.main.async { MainActor.assumeIsolated { for line in lines { deliver(line) } } }
        }
        finishIfDone()
    }

    func stderr(_ data: Data) {
        lock.lock()
        if data.isEmpty {
            stderrDone = true
        } else if errorText.count < ProcessExit.stderrCap {
            errorText.append(data.prefix(ProcessExit.stderrCap - errorText.count))
        }
        lock.unlock()
        finishIfDone()
    }

    func terminated(status: Int32, signalled: Bool) {
        lock.lock()
        exit = (status, signalled)
        lock.unlock()
        finishIfDone()
    }

    private func finishIfDone() {
        lock.lock()
        guard stdoutDone, stderrDone, let exit, !delivered else {
            lock.unlock()
            return
        }
        delivered = true
        let result = ProcessExit(status: exit.0, stderr: String(decoding: errorText, as: UTF8.self), signalled: exit.1)
        lock.unlock()
        let deliver = onExit
        DispatchQueue.main.async { MainActor.assumeIsolated { deliver(result) } }
    }
}

@MainActor
private final class LiveProcess: RunningProcess {
    private let process: Process
    private var killArmed = false

    init(process: Process) { self.process = process }

    var pid: Int32 { process.processIdentifier }

    func terminate() {
        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGTERM)
    }

    func cancel() {
        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGTERM)
        guard !killArmed else { return }
        killArmed = true
        // One shot, armed only during a Stop (plan Complexity Tracking): never a repeating timer.
        let process = self.process
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
