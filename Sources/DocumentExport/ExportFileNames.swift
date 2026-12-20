import Foundation

/// File names for an export that writes one file per page.
///
/// Page numbers are padded to the width of the largest page number in the
/// document, so the files sort in page order in Finder and Files.
public enum ExportFileNames {
    /// `report-p01.png`, `report-p02.png`, … for a document with 10 to 99 pages.
    ///
    /// A single page keeps the plain base name, such as `report.png`.
    public static func pages(
        base: String, numbers: [Int], pageCount: Int, pathExtension: String
    ) -> [String] {
        let name = sanitized(base)
        guard numbers.count > 1 else {
            return numbers.map { _ in "\(name).\(pathExtension)" }
        }
        let width = String(max(pageCount, numbers.max() ?? 1)).count
        return numbers.map { number in
            let digits = String(number)
            let padded = String(repeating: "0", count: max(0, width - digits.count)) + digits
            return "\(name)-p\(padded).\(pathExtension)"
        }
    }

    /// The base name without characters that would leave the chosen folder
    /// or hide the file.
    public static func sanitized(_ base: String) -> String {
        let cleaned = base.map { character -> Character in
            switch character {
            case "/", "\\", ":": "-"
            default: character.isNewline ? " " : character
            }
        }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces)
        let visible = trimmed.drop { $0 == "." }
        return visible.isEmpty ? "Export" : String(visible)
    }
}
