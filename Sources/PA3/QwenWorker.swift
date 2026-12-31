import Darwin
import Foundation

/// One local MLX process shared by the three mutually exclusive microphone hosts.
/// Only the transcription threads perform blocking pipe I/O.
final class QwenWorker: @unchecked Sendable {
    static let shared = QwenWorker()

    static var python: URL {
        userDataDirectory().appendingPathComponent("qwen-asr/current/bin/python")
    }

    static var isConfigured: Bool {
        FileManager.default.isExecutableFile(atPath: python.path)
    }

    struct Reply: Decodable {
        let text: String?
        let language: String?
        let times: [[Double]]?
    }

    private final class Child {
        let process = Process()
        let input = Pipe()
        let output = Pipe()

        let engine: DictationEngine

        init(engine: DictationEngine) throws {
            guard let recognizer = engine.recognizer else { throw Failure() }
            self.engine = engine
            guard QwenWorker.isConfigured else {
                Logger.error("Qwen Python environment unavailable. Run make qwen-setup on this Mac.")
                throw Failure()
            }
            let script = Bundle.main.bundlePath.hasSuffix(".app")
                ? appResourceDirectory().appendingPathComponent("qwen_asr.py")
                : URL(fileURLWithPath: "Resources/Dictation/qwen_asr.py")
            process.executableURL = QwenWorker.python
            process.arguments = ["-I", "-B", "-u", script.path] + [recognizer.folder, QwenModel.aligner.folder].map {
                SpeechRuntime.models.appendingPathComponent($0).path
            }
            process.standardInput = input
            process.standardOutput = output
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
        }

        func read(_ count: Int) throws -> Data {
            var result = Data()
            while result.count < count {
                guard let block = try output.fileHandleForReading.read(upToCount: count - result.count),
                      !block.isEmpty else { throw Failure() }
                result.append(block)
            }
            return result
        }

        func reply() throws -> Reply {
            let length = try read(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
            guard (1...16_777_216).contains(length) else { throw Failure() }
            return try JSONDecoder().decode(Reply.self, from: read(length))
        }

        func bounded<T>(_ action: () throws -> T) rethrows -> T {
            let timer = DispatchSource.makeTimerSource()
            timer.schedule(deadline: .now() + 30)
            timer.setEventHandler { [process] in
                if process.isRunning { process.terminate() }
            }
            timer.resume()
            defer { timer.cancel() }
            return try action()
        }
    }

    struct Failure: Error {}
    private let lock = NSLock()
    private var child: Child?

    func start(engine: DictationEngine) throws {
        try lock.withLock {
            if let child, child.process.isRunning {
                if child.engine == engine { return }
                child.process.terminate()
            }
            child = nil
            let next = try Child(engine: engine)
            do {
                _ = try next.bounded { try next.reply() }
                child = next
                Logger.info("Qwen3-ASR ready engine=\(engine.rawValue) pid=\(next.process.processIdentifier)")
            } catch {
                if next.process.isRunning { next.process.terminate() }
                throw error
            }
        }
    }

    func request(_ op: String, samples: ArraySlice<Float> = [], context: String = "",
                 reset: Bool = false, final: Bool = false) throws -> Reply {
        try lock.withLock {
            guard let child, child.process.isRunning else { throw Failure() }
            do {
                return try child.bounded {
                    var header = try JSONSerialization.data(withJSONObject: [
                        "op": op, "samples": samples.count, "context": context, "reset": reset, "final": final
                    ])
                    header.append(10)
                    let pipe = child.input.fileHandleForWriting
                    try pipe.write(contentsOf: header)
                    if !samples.isEmpty {
                        try samples.withUnsafeBytes { try pipe.write(contentsOf: Data($0)) }
                    }
                    return try child.reply()
                }
            } catch {
                if child.process.isRunning { child.process.terminate() }
                self.child = nil
                throw error
            }
        }
    }

    func stop() {
        lock.withLock {
            if let child, child.process.isRunning { child.process.terminate() }
            child = nil
        }
    }
}

/// Tracks exactly which samples the worker owns. A verified trim or dictionary
/// edit invalidates the prefix and replays only the retained provisional audio.
final class QwenStream {
    private var offset: Int?
    private var prompt = ""
    private var sent = 0

    func hasPrefix(at offset: Int) -> Bool { self.offset == offset }

    func next(_ samples: [Float], offset: Int, prompt: String) -> (reset: Bool, pcm: ArraySlice<Float>) {
        let reset = self.offset != offset || self.prompt != prompt || samples.count < sent
        let from = reset ? 0 : sent
        self.offset = offset
        self.prompt = prompt
        sent = samples.count
        return (reset, samples[from...])
    }

    func align(_ tokens: [TimedToken], duration: Double, padding: Double) throws -> [TimedToken]? {
        guard let times = try QwenWorker.shared.request("align").times, times.count == tokens.count else { return nil }
        var aligned: [TimedToken] = []
        for (token, pair) in zip(tokens, times) {
            guard pair.count == 2, pair[0] >= 0, pair[1] >= pair[0], pair[1] <= duration + padding + 0.2,
                  max(0, pair[0] - padding) >= (aligned.last?.start ?? 0) else { return nil }
            aligned.append(TimedToken(text: token.text, start: max(0, pair[0] - padding), end: max(0, pair[1] - padding)))
        }
        return aligned
    }

    static func safeEnd(_ words: [String]) -> Bool {
        // Qwen often adds periods after conjunctions during a thinking pause.
        guard let last = words.last else { return false }
        let word = last.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return !["and", "or", "but", "then", "the", "a", "an", "to", "is", "are", "was", "of",
                 "for", "with", "at", "in", "on", "that", "around", "because", "if"].contains(word)
    }
}
