import Darwin
import Foundation

actor BundledCleanupModel {
    static let shared = BundledCleanupModel(
        executable: Bundle.main.url(forAuxiliaryExecutable: "FlowCleanup"),
        model: Bundle.main.url(forResource: "cleanup", withExtension: "gguf")
    )

    private let executable: URL?
    private let model: URL?
    private var runner: Runner?

    init(executable: URL?, model: URL?) {
        self.executable = executable
        self.model = model
    }

    func choose(_ prompt: String) -> [Int]? {
        guard !Task.isCancelled, let executable, let model else { return nil }
        let data = Data(prompt.utf8)
        guard !data.isEmpty, data.count <= 16_384 else { return nil }
        do {
            if runner?.process.isRunning != true {
                runner = nil
                runner = try Runner(executable: executable, model: model)
            }
            guard let runner else { return nil }
            let answer = try runner.request(data)
            return try JSONDecoder().decode([Int].self, from: answer)
        } catch {
            // A stalled or exited helper will be restarted on the next optional edit.
            runner = nil
            return nil
        }
    }

    private final class Runner {
        let process = Process()
        private let input: FileHandle
        private let output: FileHandle

        init(executable: URL, model: URL) throws {
            let requests = Pipe()
            let responses = Pipe()
            input = requests.fileHandleForWriting
            output = responses.fileHandleForReading
            guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw RunnerError.unavailable }
            process.executableURL = executable
            process.arguments = [model.path]
            process.standardInput = requests
            process.standardOutput = responses
            process.standardError = FileHandle.nullDevice
            process.environment = [:]
            try process.run()
        }

        deinit {
            try? input.close()
            try? output.close()
            if process.isRunning { process.terminate() }
        }

        func request(_ payload: Data) throws -> Data {
            var frame = Data("\(payload.count)\n".utf8)
            frame.append(payload)
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            try input.write(contentsOf: frame)

            var bytes = [UInt8](repeating: 0, count: 256)
            var reply = Data()
            while !Task.isCancelled, ContinuousClock.now < deadline, reply.count < 512 {
                var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 40)
                if ready < 0 && errno == EINTR { continue }
                if ready < 0 { break }
                if ready == 0 { continue }
                let count = bytes.withUnsafeMutableBytes {
                    Darwin.read(output.fileDescriptor, $0.baseAddress!, $0.count)
                }
                if count <= 0 { break }
                let received = bytes.prefix(count)
                if let newline = received.firstIndex(of: 10) {
                    reply.append(contentsOf: received[..<newline])
                    return reply
                }
                reply.append(contentsOf: received)
            }

            throw RunnerError.unavailable
        }
    }

    private enum RunnerError: Error { case unavailable }
}
