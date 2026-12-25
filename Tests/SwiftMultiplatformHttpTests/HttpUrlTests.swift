import SwiftMultiplatformHttp
import XCTest

final class HttpUrlTests: XCTestCase {
    func testPartsAreEscaped() {
        let url = HttpUrl("https://a.b/v1").addPathSegment("x/y z").addQueryParameter("q", "Amélie & co").addQueryParameter("k=", "1+1")
        XCTAssertEqual("\(url)", "https://a.b/v1/x%2Fy%20z?q=Am%C3%A9lie%20%26%20co&k%3D=1%2B1")
    }
    func testABaseWithASlashOrAQuery() {
        XCTAssertEqual("\(HttpUrl("https://a.b/").addQueryParameter("i", "1"))", "https://a.b/?i=1")
        XCTAssertEqual("\(HttpUrl("https://a.b/").addPathSegment("c"))", "https://a.b/c")
        XCTAssertEqual("\(HttpUrl("https://a.b/?x=1").addQueryParameter("i", "2"))", "https://a.b/?x=1&i=2")
    }
    func testNoValueIsLeftOut() {
        XCTAssertEqual(HttpRequest(HttpUrl("https://a.b").addQueryParameter("i", nil)).url, "https://a.b")
    }

    func testNeitherAFragmentNorADotSegmentChangesWhereTheRequestGoes() {
        XCTAssertEqual("\(HttpUrl("https://a.b/c#top").addQueryParameter("q", "1"))", "https://a.b/c?q=1")
        XCTAssertEqual("\(HttpUrl("https://a.b/c").addPathSegment("..").addPathSegment("."))", "https://a.b/c")
    }
}
