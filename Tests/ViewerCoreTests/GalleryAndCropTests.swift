import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ViewerCore

final class GalleryAndCropTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directory = ImageFolder.canonicalURL(directory)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testFinderSelectionAndFilteringPreserveScopeAndOrder() throws {
        let names = ["Výlet10.png", "Výlet2.png", "doma.png", "text.txt"]
        let urls = names.map { directory.appendingPathComponent($0) }
        for (i, url) in urls.enumerated() { try Data(repeating: 0, count: i).write(to: url) }
        let selected = try ImageFolder.selection([urls[2], urls[0], urls[2]])
        XCTAssertEqual(selected, [urls[2], urls[0]])
        let fromFolder = try ImageFolder.selection([directory, urls[2]])
        XCTAssertEqual(fromFolder, [urls[2], urls[1], urls[0]])
        let bySize = GalleryOrder.fileSize.sorted(selected)
        XCTAssertEqual(bySize, [urls[2], urls[0]])
        XCTAssertEqual(GalleryOrder.matching("VYLET", in: fromFolder), [urls[1], urls[0]])
        XCTAssertEqual(GalleryOrder.matching("xyz", in: fromFolder), [])
        XCTAssertEqual(GalleryOrder.matching("", in: bySize), bySize)
    }

    func testCaptureDateUsesEmbeddedOriginalAndSortsUndatedLast() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        func photo(_ name: String, _ date: String?) throws -> URL {
            let url = directory.appendingPathComponent(name)
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            let exif = date.map { [kCGImagePropertyExifDateTimeOriginal: $0] } ?? [:]
            CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return url
        }
        let first = try photo("first.jpg", "2020:06:01 10:00:00")
        let last = try photo("last.jpg", "2024:06:01 10:00:00")
        let missing = try photo("a.jpg", nil)
        XCTAssertEqual(GalleryOrder.captureDate.sorted([first, missing, last]), [last, first, missing])
    }

    func testFixedAspectReverseDragAndMovingAtImageEdges() {
        let size = CGSize(width: 301, height: 203)
        let start = CGPoint(x: 270, y: 180)
        for (aspect, w, h) in [(CropSelection.Aspect.square, 1, 1), (.fourThree, 4, 3), (.sixteenNine, 16, 9)] {
            let rect = CropSelection.rect(from: start, to: CGPoint(x: -10, y: 20), within: size, aspect: aspect)
            XCTAssertEqual(rect.maxX, start.x)
            XCTAssertEqual(rect.maxY, start.y)
            XCTAssertEqual(rect.width * CGFloat(h), rect.height * CGFloat(w))
            let moved = CropSelection.moved(rect, by: CGPoint(x: 2000, y: -1000), within: size)
            XCTAssertEqual(moved.size, rect.size)
            XCTAssertEqual(moved.maxX, size.width)
            XCTAssertEqual(moved.minY, 0)
            let normalized = CGRect(x: moved.minX / size.width, y: 0,
                                    width: moved.width / size.width, height: moved.height / size.height)
            XCTAssertEqual(CropSelection.pixels(for: normalized, in: size), moved)
        }
    }

    func testFreeCropClampsToImageAndRoundsToPixels() {
        XCTAssertEqual(CropSelection.rect(from: CGPoint(x: 20.7, y: 21.3), to: CGPoint(x: 40, y: -2),
                                          within: CGSize(width: 31, height: 100), aspect: .free),
                       CGRect(x: 21, y: 0, width: 10, height: 21))
    }
}
