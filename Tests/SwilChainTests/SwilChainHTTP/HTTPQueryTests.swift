// HTTPServer.query: form and query strings, with bad percent-encoding and empty names.
@_spi(Internal) import SwilChainHTTP
import Foundation
import XCTest

final class HTTPQueryTests: XCTestCase {
    func testQueryParsingSurvivesBadPercentEncodingAndEmptyNames() {
        XCTAssertEqual(HTTPServer.query("a=%zz&=x&b=1+2&c&d=%41"), ["a": "", "b": "1 2", "c": "", "d": "A"])
        XCTAssertEqual(HTTPServer.query("a=&b==c&&"), ["a": "", "b": "=c"])
        XCTAssertEqual(HTTPServer.form(Data("code=12%2034&state=s".utf8)), ["code": "12 34", "state": "s"])
    }
}
