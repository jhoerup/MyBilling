import Foundation
import AppKit
import UniformTypeIdentifiers

enum CSVExport {
    nonisolated static func escape(_ value: String) -> String {
        // Excel-friendly CSV escaping.
        if value.contains("\"") || value.contains(separator) || value.contains(",") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    /// Semicolon, because Excel with Danish (and most European) settings expects it
    /// and otherwise puts a whole row into one column.
    nonisolated static let separator = ";"

    nonisolated static func makeCSV(headers: [String], rows: [[String]]) -> String {
        var lines: [String] = []
        lines.reserveCapacity(rows.count + 1)
        lines.append(headers.map(escape).joined(separator: separator))
        for row in rows {
            lines.append(row.map(escape).joined(separator: separator))
        }

        // Add UTF-8 BOM for Excel (better Unicode handling).
        return "\u{FEFF}" + lines.joined(separator: "\n") + "\n"
    }

    @MainActor
    static func saveCSV(defaultFileName: String, csv: String) throws {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = defaultFileName.hasSuffix(".csv") ? defaultFileName : "\(defaultFileName).csv"

        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        try csv.write(to: url, atomically: true, encoding: .utf8)
    }
}

