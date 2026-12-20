#if canImport(CoreGraphics)
import CoreGraphics
import Foundation

/// A PDF with `pages` pages of 200 x 300 points, each with a colored box.
func makePDF(pages: Int = 1, box: CGRect = CGRect(x: 0, y: 0, width: 200, height: 300)) throws -> Data {
    let storage = NSMutableData()
    guard let consumer = CGDataConsumer(data: storage as CFMutableData) else { throw FixtureError.context }
    var mediaBox = box
    guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
        throw FixtureError.context
    }
    for page in 0..<pages {
        context.beginPDFPage(nil)
        context.setFillColor(red: 0.8, green: 0.1, blue: CGFloat(page % 3) / 3, alpha: 1)
        context.fill(CGRect(x: 20, y: 30, width: 90, height: 80))
        context.endPDFPage()
    }
    context.closePDF()
    return storage as Data
}

enum FixtureError: Error { case context }
#endif
