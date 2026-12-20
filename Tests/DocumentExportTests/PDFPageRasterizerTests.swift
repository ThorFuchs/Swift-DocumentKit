#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import DocumentExport

@Test func rasterPlanUsesTheCropBox() throws {
    let pdf = try makePDF(pages: 3)
    let plan = try PDFPageRasterizer.plan(pdf, options: PDFRasterOptions(selection: .ranges("1,3"), dpi: 144))
    #expect(plan.sourcePageCount == 3)
    #expect(plan.pages.map(\.number) == [1, 3])
    #expect(
        plan.pages.first?.dimensions
            == (try ExportBitmapDimensions(
                widthPoints: 200, heightPoints: 300, rotation: 0, dpi: 144)))
    #expect(plan.totalPixels == 2 * 400 * 600)
}

@Test func pagesRenderAsPNGAndJPEG() throws {
    let pdf = try makePDF(pages: 2)
    for encoding in [PDFRasterEncoding.png, .jpg] {
        let pages = try PDFPageRasterizer.render(pdf, options: PDFRasterOptions(dpi: 72, encoding: encoding))
        #expect(pages.map(\.number) == [1, 2])
        let first = try #require(pages.first)
        let source = try #require(CGImageSourceCreateWithData(first.data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 200 && image.height == 300)
    }
}

@Test func rasterOptionsAreChecked() throws {
    let pdf = try makePDF(pages: 2)
    #expect(throws: PDFPageRasterizer.Failure.invalidOptions) {
        try PDFPageRasterizer.plan(pdf, options: PDFRasterOptions(dpi: 600))
    }
    #expect(throws: PDFPageRasterizer.Failure.invalidOptions) {
        try PDFPageRasterizer.plan(pdf, options: PDFRasterOptions(dpi: 96))
    }
    #expect(throws: PDFPageRasterizer.Failure.invalidPDF) {
        try PDFPageRasterizer.plan(Data(), options: PDFRasterOptions())
    }
}
#endif
