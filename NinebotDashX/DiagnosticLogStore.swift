import Foundation

/// In-memory ring buffer of diagnostic lines, exportable as .txt.
final class DiagnosticLogStore: ObservableObject {
    @Published private(set) var lines: [String] = []
    private let maxLines = 500
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func log(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)"
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lines.append(line)
            if self.lines.count > self.maxLines { self.lines.removeFirst(self.lines.count - self.maxLines) }
        }
    }

    func exportText() -> String {
        "================ NinebotDash 诊断日志 ================\n"
            + lines.joined(separator: "\n")
    }

    func clear() {
        DispatchQueue.main.async { [weak self] in self?.lines.removeAll() }
    }
}
