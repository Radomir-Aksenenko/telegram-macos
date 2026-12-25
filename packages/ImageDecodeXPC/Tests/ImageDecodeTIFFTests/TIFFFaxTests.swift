import ImageDecodeTIFF
import XCTest

final class TIFFFaxTests: XCTestCase {
    private func reds(_ file: [UInt8]) -> [UInt8]? {
        guard let picture = TIFFPicture(file, page: 0),
              let pixels = picture.premultipliedBGRA(width: picture.width, height: picture.height, isTurned: false, isCancelled: { false }, jpeg: { _, _, _ in nil }) else { return nil }
        return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0 + 2] }
    }

    func testTruncatedFaxRunsAreNotDecodedFromZeroPadding() {
        let group3Truncated = TIFFWriter(18, 1, bits: 1, photometric: 0, compression: 3, cells: [[0x35, 0x02]])
        let group3Complete = TIFFWriter(18, 1, bits: 1, photometric: 0, compression: 3, cells: [[0x35, 0x02, 0x00]])
        XCTAssertEqual(reds(group3Truncated.file), [UInt8](repeating: 255, count: 18))
        XCTAssertEqual(reds(group3Complete.file), [UInt8](repeating: 0, count: 18))

        let group4Truncated = TIFFWriter(10, 1, bits: 1, photometric: 0, compression: 4, cells: [[0x26, 0xA1]])
        let group4Complete = TIFFWriter(10, 1, bits: 1, photometric: 0, compression: 4, cells: [[0x26, 0xA1, 0x00]])
        XCTAssertEqual(reds(group4Truncated.file), [UInt8](repeating: 255, count: 10))
        XCTAssertEqual(reds(group4Complete.file), [UInt8](repeating: 0, count: 10))
    }
}
