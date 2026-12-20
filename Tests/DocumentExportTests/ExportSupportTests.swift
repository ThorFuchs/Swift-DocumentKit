import Foundation
import Testing

@testable import DocumentExport

@Test func rangesNormalizeAndRejectInvalidInput() throws {
    #expect(try ExportPageSelection.ranges("8, 1-3, 2, 5").resolve(pageCount: 8) == [1, 2, 3, 5, 8])
    #expect(try ExportPageSelection.single(7).resolve(pageCount: 7) == [7])
    for input in ["", "1,", "2-1", "1--2", "+1", "1, ,2", "9999999999999999999999999"] {
        #expect(throws: ExportPageSelection.Failure.invalidSyntax) {
            try ExportPageSelection.ranges(input).resolve(pageCount: 8)
        }
    }
    #expect(throws: ExportPageSelection.Failure.outOfBounds) {
        try ExportPageSelection.ranges("1-9").resolve(pageCount: 8)
    }
    #expect(throws: ExportPageSelection.Failure.tooManyPages) {
        try ExportPageSelection.ranges("1-5").resolve(pageCount: 8, maximumPages: 4)
    }
}

@Test func dimensionsUseRotationAndDPI() throws {
    let a = try ExportBitmapDimensions(widthPoints: 200, heightPoints: 300, rotation: 90, dpi: 144)
    #expect(a.width == 600 && a.height == 400 && a.rgbaBytes == 960_000)
    let b = try ExportBitmapDimensions(widthPoints: 72, heightPoints: 36, rotation: 0, dpi: 600)
    #expect(b.width == 600 && b.height == 300)
    #expect(throws: ExportPageSelection.Failure.outOfBounds) {
        try ExportBitmapDimensions(widthPoints: .infinity, heightPoints: 1, rotation: 0, dpi: 72)
    }
}

@Test func allPagesRespectTheLimit() throws {
    #expect(try ExportPageSelection.all.resolve(pageCount: 3) == [1, 2, 3])
    #expect(throws: ExportPageSelection.Failure.tooManyPages) {
        try ExportPageSelection.all.resolve(pageCount: 5, maximumPages: 4)
    }
    #expect(throws: ExportPageSelection.Failure.outOfBounds) {
        try ExportPageSelection.all.resolve(pageCount: 0)
    }
}

@Test func pageFileNamesSortInPageOrder() {
    #expect(
        ExportFileNames.pages(base: "report", numbers: [1, 2, 10], pageCount: 12, pathExtension: "png")
            == ["report-p01.png", "report-p02.png", "report-p10.png"])
    #expect(
        ExportFileNames.pages(base: "report", numbers: [3], pageCount: 12, pathExtension: "jpg")
            == ["report.jpg"])
    #expect(ExportFileNames.pages(base: "a", numbers: [], pageCount: 1, pathExtension: "png").isEmpty)
}

@Test func baseNamesStayInTheChosenFolder() {
    #expect(ExportFileNames.sanitized("../secret/plan") == "-secret-plan")
    #expect(ExportFileNames.sanitized(".hidden") == "hidden")
    #expect(ExportFileNames.sanitized("  ") == "Export")
    #expect(ExportFileNames.sanitized("Kapitel 1: Start") == "Kapitel 1- Start")
}

@Test func optimizationIsAvailableEverywhere() {
    #expect(PDFOutputOptimization.allCases == [.original, .screen, .compact])
}
