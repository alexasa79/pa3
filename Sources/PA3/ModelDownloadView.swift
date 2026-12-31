import SwiftUI

struct ModelDownloadView: View {
    @ObservedObject var manager: ModelDownloadManager
    var close: () -> Void

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // Keep tokenizer and configuration files with their model in the UI.
    private var groups: [[SpeechModel]] {
        var rows: [[SpeechModel]] = []
        for model in manager.models {
            if rows.last?.first?.name == model.name {
                rows[rows.count - 1].append(model)
            } else {
                rows.append([model])
            }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: manager.ready ? "checkmark.waveform" : "waveform")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 58, height: 58)
                    .background(Color(nsColor: PaperTheme.ink).opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 7) {
                    Text(manager.ready ? "PA3 is ready" : "Preparing PA3")
                        .font(.system(size: 25, weight: .semibold))
                    Text("Download models once. They stay on this Mac for offline use.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    let model = group[0]
                    let installed = group.allSatisfy { manager.installed.contains($0.id) }
                    let active = group.contains { manager.currentID == $0.id }
                    HStack(spacing: 12) {
                        Image(systemName: installed ? "checkmark.circle.fill" :
                                active ? "arrow.down.circle.fill" : "circle.dashed")
                            .font(.system(size: 20))
                            .foregroundStyle(installed ? Color.green :
                                             active ? Color(nsColor: PaperTheme.ink) : Color.secondary.opacity(0.5))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.name).font(.system(size: 13, weight: .medium))
                            Text(group.count == 1 ? model.detail : String(model.detail.prefix { $0 != "·" })).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(installed ? "Ready" : size(group.reduce(0) { $0 + $1.bytes }))
                            .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    if index < groups.count - 1 { Divider().padding(.leading, 46) }
                }
            }
            .background(Color(nsColor: PaperTheme.cream), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.07)))

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(manager.verifying ? "Checking download" : manager.ready ? "All models installed" : "Models")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("\(Int(manager.fraction * 100))%")
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
                ProgressView(value: manager.fraction)
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Model download")
                    .accessibilityValue("\(Int(manager.fraction * 100)) percent")
                if manager.running {
                    Text("\(size(manager.completedBytes + manager.currentBytes)) of \(size(manager.totalBytes))")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(manager.status)
                    .font(.system(size: 12))
                    .foregroundStyle(manager.error == nil ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                if manager.running {
                    Button("Cancel") { manager.cancel() }
                } else if manager.ready {
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                } else {
                    Button("Close", action: close)
                    Button("Retry") { manager.start() }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 500)
        .background(Color(nsColor: PaperTheme.canvas))
        .tint(Color(nsColor: PaperTheme.ink))
    }
}
