import CoreGraphics
import Foundation
import Testing
@testable import Bittern

struct LogoSVGTests {
    /// The color of the pixel at `x`, `y` of an 18 by 18 rendering, from the
    /// top left, as red, green, blue and alpha.
    private func pixel(_ x: Int, _ y: Int, in body: String) throws -> [Int] {
        let svg = #"<svg width="18" height="18" xmlns="http://www.w3.org/2000/svg">\#(body)</svg>"#
        let image = try LogoSVG(data: Data(svg.utf8)).image(longestSide: 18)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: 18 * 18 * 4)
        let context = try #require(CGContext(
            data: &bytes, width: 18, height: 18, bitsPerComponent: 8, bytesPerRow: 18 * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 18, height: 18))
        return bytes[((y * 18 + x) * 4)..<((y * 18 + x) * 4 + 4)].map(Int.init)
    }

    @Test func shapesAreDrawnInPlaceAndInOrder() throws {
        let body = ##"<path fill="#f00" d="M0 0h18v18H0z"/><rect x="9" y="0" width="9" height="9" fill="#00ff00"/>"##
        #expect(try pixel(4, 4, in: body) == [255, 0, 0, 255])
        #expect(try pixel(13, 4, in: body) == [0, 255, 0, 255])
        #expect(try pixel(13, 13, in: body) == [255, 0, 0, 255])
    }

    @Test func pathsWithoutAFillAreBlackAndTheRestIsClear() throws {
        let body = #"<path d="M0 0h9v18H0z"/>"#
        #expect(try pixel(4, 9, in: body) == [0, 0, 0, 255])
        #expect(try pixel(13, 9, in: body) == [0, 0, 0, 0])
    }

    /// Logos write an arc's flags without separators, as in `a9 9 0 0118 0`.
    @Test func compactArcFlagsAreReadAsSingleDigits() throws {
        let body = ##"<path fill="#00f" d="M0 9a9 9 0 0118 0z"/>"##
        #expect(try pixel(9, 4, in: body) == [0, 0, 255, 255])
        #expect(try pixel(9, 13, in: body) == [0, 0, 0, 0])
    }

    @Test func gradientsRunBetweenTheirStops() throws {
        let body = """
        <path fill="url(#a)" d="M0 0h18v18H0z"/>
        <defs><linearGradient id="a" x1="0" y1="0" x2="18" y2="0" gradientUnits="userSpaceOnUse">
        <stop stop-color="#f00"/><stop offset="1" stop-color="#00f"/></linearGradient></defs>
        """
        let left = try pixel(0, 9, in: body)
        let right = try pixel(17, 9, in: body)
        #expect(left[0] > 230 && left[2] < 25)
        #expect(right[0] < 25 && right[2] > 230)
    }

    /// Whatever isn't understood fails the logo instead of being left out,
    /// so a placeholder shows rather than a wrong picture.
    @Test(arguments: [
        #"<text x="1" y="9">A</text>"#,
        #"<path d="M0 0h18v18H0z" filter="url(#f)"/>"#,
        #"<path d="M0 0h18v18H0z" fill="nosuchcolor"/>"#,
        #"<path d="M0 0h18v18H0z" fill="url(#missing)"/>"#,
        #"<path d="M0 0 q"/>"#
    ])
    func anythingUnknownFailsTheImage(body: String) {
        #expect(throws: LogoSVGError.self) { _ = try pixel(9, 9, in: body) }
    }

    @Test func otherDocumentsAreRefused() {
        #expect(throws: LogoSVGError.self) { try LogoSVG(data: Data("<html></html>".utf8)) }
        #expect(throws: LogoSVGError.self) { try LogoSVG(data: Data("not found".utf8)) }
    }
}
