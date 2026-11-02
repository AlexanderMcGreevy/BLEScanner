import BLECore
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

// Export files for ShareLink. The file is only built when the owner actually
// picks a share destination, so tapping Export never blocks the screen.

/// Full-fidelity JSON (can be imported back with "Import backup").
struct BackupJSONFile: Transferable {
    let persistence: Persistence
    let profileID: UUID?
    let baseName: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            let document = try await file.persistence.makeBackup(profileID: file.profileID)
            return SentTransferredFile(try ExportFiles.write(try document.encoded(), name: file.baseName + ".json"))
        }
    }
}

/// One row per stored sighting, for spreadsheets.
struct SightingsCSVFile: Transferable {
    let persistence: Persistence
    let profileID: UUID?
    let baseName: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let document = try await file.persistence.makeBackup(profileID: file.profileID)
            let csv = SightingsCSV.make(from: document)
            return SentTransferredFile(try ExportFiles.write(Data(csv.utf8), name: file.baseName + ".csv"))
        }
    }
}

enum ExportFiles {
    /// Writes to a temporary folder that iOS cleans up on its own.
    static func write(_ data: Data, name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// "BLEScanner-2026-11-02-1805" plus an optional suffix.
    static func baseName(_ suffix: String? = nil) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let safeSuffix = suffix.map { "-" + $0.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(30) } ?? ""
        return "BLEScanner-\(formatter.string(from: Date()))\(safeSuffix)"
    }
}
