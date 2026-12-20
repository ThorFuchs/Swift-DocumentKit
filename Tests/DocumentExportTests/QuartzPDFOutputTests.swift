#if os(macOS) && canImport(Quartz)
import Foundation
import CoreGraphics
import PDFKit
import Testing
@testable import DocumentExport

@Test @MainActor func quartzRejectsUnknownFilterWithoutWritingAnything() throws {
    #expect(throws: QuartzPDFOutput.Failure.unavailable) {
        try QuartzPDFOutput.apply(Data(), profileID: "../untrusted.qfilter")
    }
}

@Test @MainActor func installedQuartzFilterCandidatePreservesSimplePageGeometry() throws {
    // Real SDK filter execution, only if this actual OS has a system size
    // filter. The explicit guard reports an unavailable filter, not a pass.
    let profile = try #require(
        QuartzPDFOutput.profiles().first {
            $0.id == "Reduce File Size.qfilter"
        }, "Install/identify the actual system Reduce File Size filter for this acceptance gate.")
    let original = try makePDF()
    let box = CGRect(x: 0, y: 0, width: 200, height: 300)
    let result = try QuartzPDFOutput.apply(original, profileID: profile.id)
    let document = try #require(PDFDocument(data: result))
    #expect(document.pageCount == 1)
    #expect(document.page(at: 0)?.bounds(for: .mediaBox) == box)
    // Geometry smoke test only; color/profile effect and external validation
    // still require independent inspection of real publication fixtures.
}
#endif
