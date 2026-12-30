import SwiftMultiplatformHttp
import XCTest

final class ErrorAddressTests: XCTestCase {
    func testAnErrorNamesNoLoginFromTheAddress() async {
        let address = "ftp://name:made-up-password@media.example/films?api_key=made-up-key#made-up-mark"
        do {
            _ = try await FakeHttp { _ in FakeHttp.Reply() }.send(HttpRequest(address))
            XCTFail("an ftp address was sent")
        } catch {
            XCTAssertEqual(error as? HttpError, .invalidRequest("not an http URL: ftp://media.example/films"))
        }
    }
}
