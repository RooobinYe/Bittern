import Foundation
import Testing
@testable import Bittern

struct JSONValueParserTests {
    @Test(arguments: [
        #"{"m":"qsd","p":["qs_1",{"n":"NASDAQ:AAPL","s":"ok","v":{"lp":202.79,"ch":-1.2e-3,"x":null,"live":true}}]}"#,
        #" [ 1 , -0 , 0.1 , 1E+2 , 12345678901234567890 , 0.30000000000000004 , 1.7976931348623157e308 ] "#,
        #"["\u00e9\ud83d\ude00\n\"\\\/","é😀",""]"#,
        #"{"a":1,"b":3,"a":2,"a":4}"#,
        "[]", "{}", "null", "false", "3", #""x""#
    ])
    func readsWhatJSONDecoderReads(text: String) throws {
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(try JSONValue(parsing: text) == expected)
    }

    @Test(arguments: [
        "", " ", "[1,]", "[1 2]", "[", "{", #"{"a"}"#, #"{"a":}"#, #"{a:1}"#, "01", "1.", ".5", "+1", "-", "1e",
        "nul", "true false", #""open"#, #""\x""#, #""\ud83d""#, "\"\n\"", "NaN", "1e999"
    ])
    func refusesAnythingElse(text: String) {
        #expect(throws: TradingViewError.self) { try JSONValue(parsing: text) }
    }

    @Test func refusesNestingTooDeepForTheStack() {
        let text = String(repeating: "[", count: 100_000)
        #expect(throws: TradingViewError.self) { try JSONValue(parsing: text) }
    }
}
