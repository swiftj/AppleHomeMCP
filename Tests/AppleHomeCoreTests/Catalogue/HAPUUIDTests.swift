import XCTest
@testable import AppleHomeCore

final class HAPUUIDTests: XCTestCase {
    private let television = "000000D8-0000-1000-8000-0026BB765291"
    private let speaker = "00000113-0000-1000-8000-0026BB765291"

    func testShortFormsExpandToTheFullUUID() {
        XCTAssertEqual(HAPUUID.normalize("D8"), television)
        XCTAssertEqual(HAPUUID.normalize("d8"), television)
        XCTAssertEqual(HAPUUID.normalize("0xD8"), television)
        XCTAssertEqual(HAPUUID.normalize("0Xd8"), television)
        XCTAssertEqual(HAPUUID.normalize("000000D8"), television)
        XCTAssertEqual(HAPUUID.normalize(" D8 "), television)
        XCTAssertEqual(HAPUUID.normalize("113"), speaker)
    }

    func testFullUUIDIsUpperCasedWhateverItsCase() {
        XCTAssertEqual(HAPUUID.normalize("000000d8-0000-1000-8000-0026bb765291"), television)
        XCTAssertEqual(HAPUUID.normalize(television), television)
    }

    func testFullUUIDShortensWithoutLeadingZeros() {
        XCTAssertEqual(HAPUUID.short(television), "D8")
        XCTAssertEqual(HAPUUID.short("000000d8-0000-1000-8000-0026bb765291"), "D8")
        XCTAssertEqual(HAPUUID.short(speaker), "113")
        XCTAssertEqual(HAPUUID.short("0x0D8"), "D8")
        XCTAssertEqual(HAPUUID.short("00000000-0000-1000-8000-0026BB765291"), "0")
    }

    func testVendorUUIDPassesThroughUntouched() {
        let vendor = "e863f10a-079e-48ff-8f27-9c2605a29f52"
        XCTAssertEqual(HAPUUID.normalize(vendor), vendor)
        XCTAssertNil(HAPUUID.short(vendor))
        XCTAssertFalse(HAPUUID.isAppleDefined(vendor))
        XCTAssertTrue(HAPUUID.isAppleDefined(television))
        XCTAssertTrue(HAPUUID.isAppleDefined("D8"))
    }

    func testTextThatIsNeitherFormPassesThroughUntouched() {
        for text in ["", "Brightness", "0x", "123456789", "000000D8-0000-1000-8000-0026BB76529"] {
            XCTAssertEqual(HAPUUID.normalize(text), text)
            XCTAssertNil(HAPUUID.short(text))
        }
    }
}
