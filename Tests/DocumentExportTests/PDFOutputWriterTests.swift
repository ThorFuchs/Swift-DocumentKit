#if canImport(PDFKit)
import CoreGraphics
import Foundation
import PDFKit
import Testing

@testable import DocumentExport

@Test @MainActor func wholeDocumentKeepsTheExactBytes() throws {
    let original = try makePDF(pages: 2)
    let unchanged = try PDFOutputWriter.make(original, expectedPageCount: 2)
    #expect(unchanged.data == original)
    #expect(!unchanged.rewritten && !unchanged.subset)
}

@Test @MainActor func optimizationKeepsPageGeometry() throws {
    let original = try makePDF()
    for optimization in [PDFOutputOptimization.screen, .compact] {
        let output = try PDFOutputWriter.make(original, expectedPageCount: 1, optimization: optimization)
        #expect(output.rewritten)
        #expect(output.pageCount == 1)
        let decoded = try #require(PDFDocument(data: output.data))
        #expect(decoded.page(at: 0)?.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 200, height: 300))
    }
}

@Test @MainActor func pageSelectionWritesASubset() throws {
    let original = try makePDF(pages: 4)
    let output = try PDFOutputWriter.make(original, expectedPageCount: 4, selection: .ranges("2-3"))
    #expect(output.subset && output.pageCount == 2)
    #expect(PDFDocument(data: output.data)?.pageCount == 2)
}

@Test @MainActor func aWrongPageCountIsRejected() throws {
    let original = try makePDF(pages: 2)
    #expect(throws: PDFOutputWriter.Failure.invalidPDF) {
        try PDFOutputWriter.make(original, expectedPageCount: 3)
    }
    #expect(throws: PDFOutputWriter.Failure.invalidPDF) {
        try PDFOutputWriter.make(Data("not a pdf".utf8), expectedPageCount: 1)
    }
}
#endif
