import Foundation

enum DictationEngine: String, CaseIterable, Sendable {
    case whisper, qwen
    case qwen17 = "qwen-1.7b"

    static let preference = "dictationEngine"
    static func selected(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: preference) ?? "") ?? .whisper
    }

    var name: String { self == .whisper ? "Whisper" : "Qwen3" }
    var title: String {
        switch self {
        case .whisper: "Whisper large-v3-turbo"
        case .qwen: "Qwen3-ASR 0.6B · 8-bit"
        case .qwen17: "Qwen3-ASR 1.7B · 8-bit"
        }
    }

    var recognizer: QwenModel? {
        switch self {
        case .whisper: nil
        case .qwen: .small
        case .qwen17: .large
        }
    }

    var isQwen: Bool { recognizer != nil }
    var optionalModels: [SpeechModel] {
        guard let recognizer else { return [] }
        return recognizer.files + QwenModel.aligner.files
    }

    var modelIDs: Set<String> {
        self == .whisper ? ["whisper"] : Set(optionalModels.map(\.id))
    }
}

struct QwenModel: Sendable {
    let folder: String
    let files: [SpeechModel]

    private init(_ folder: String, _ name: String, _ repo: String, _ revision: String,
                 weights: (Int64, String), config: (Int64, String), tokenizer: (Int64, String)) {
        self.folder = "qwen3-asr/\(folder)"
        let directory = self.folder
        let manifest: [(String, (Int64, String))] = [
            ("config.json", config), ("tokenizer_config.json", tokenizer),
            ("merges.txt", (1_671_853, "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5")),
            ("vocab.json", (2_776_833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910")),
            ("model.safetensors", weights)
        ]
        files = manifest.map { file, metadata in
            let path = "\(directory)/\(file)"
            return SpeechModel(id: path, name: name, detail: "\(repo) · \(file)", relativePath: path,
                               bytes: metadata.0, sha256: metadata.1,
                               url: URL(string: "https://huggingface.co/mlx-community/\(repo)/resolve/\(revision)/\(file)")!)
        }
    }

    static let small = QwenModel(
        "recognizer", "Qwen3-ASR 0.6B", "Qwen3-ASR-0.6B-8bit", "89e96d92ba34aca20b3e29fb10cc284097d1219f",
        weights: (1_006_229_426, "b5bfe4abc1b4c6e58b633096682ec2b6297298add1527119936107d211adf0e8"),
        config: (7187, "5d104a945fed08728ab010f12bf3ce5ab4d0794bba276d81bff5bd83ae9d2be0"),
        tokenizer: (12487, "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"))

    static let large = QwenModel(
        "recognizer-1.7b", "Qwen3-ASR 1.7B", "Qwen3-ASR-1.7B-8bit", "a8379a2e2f9e313c9292cdf1af4055ab56d50d55",
        weights: (2_463_307_541, "bf304b009cc7eca79283056f787b44c952d24ac22cec787b39732bba3c23c13c"),
        config: (7188, "1b76b3b6c655fc54595da025f7a96474ad9fa86363303fbdd61a7d8483ccfaf7"),
        tokenizer: (12487, "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"))

    static let aligner = QwenModel(
        "aligner", "Qwen3 word timing", "Qwen3-ForcedAligner-0.6B-8bit", "0e1a68e91d815300c7c9754b2a7639378b23db15",
        weights: (1_271_924_386, "be19ef8ac4326d032e7673342930b14c2df30bd68c1632493b0f563e30829f91"),
        config: (6940, "8dc126e1a4ac001acb02f3a9ca6277c8a20a25485fde293bc99eeab3aedc604d"),
        tokenizer: (12666, "3ab80063f8511deb9566e6ad438d17b7a6277fcffd52d92854112f19d36bd81c"))
}
