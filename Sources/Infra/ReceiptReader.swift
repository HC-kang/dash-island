import Foundation
import PDFKit

enum ReceiptReader {
    static func compare(_ files: [URL], now: Date) throws -> PaidComparison {
        guard files.count == 2 else { throw PaidComparison.Problem.files }
        let texts = try files.map { file -> String in
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            guard file.isFileURL, let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 5_000_000,
                  let handle = try? FileHandle(forReadingFrom: file) else { throw PaidComparison.Problem.files }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 5_000_001), data.count <= 5_000_000,
                  let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying, (1...3).contains(pdf.pageCount),
                  let text = pdf.string else { throw PaidComparison.Problem.files }
            return text
        }
        return try PaidComparison(texts: texts, now: now)
    }
}
