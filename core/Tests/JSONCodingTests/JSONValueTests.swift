import CustomDump
import Foundation
import JSONCoding
import Testing

@Suite
struct JSONValueTests {
  static let text = #"{"null":null,"true":true,"zero":0,"one":1,"half":0.5,"text":"1","list":[1,[],{}],"object":{"a":false}}"#
  static let value: JSONValue = [
    "null": nil,
    "true": true,
    "zero": 0,
    "one": 1,
    "half": 0.5,
    "text": "1",
    "list": [1, [], [:]],
    "object": ["a": false],
  ]

  @Test
  func parsesEveryKind() throws {
    expectNoDifference(try JSONValue(parsing: Data(Self.text.utf8)), Self.value)
  }

  @Test
  func encodesEveryKind() throws {
    expectNoDifference(try JSONValue(encoding: Self.value), Self.value)
  }

  @Test
  func convertsToValue() throws {
    struct Point: Codable, Hashable {
      var x: Int
      var y: Double
    }
    expectNoDifference(try JSONValue(encoding: Point(x: 1, y: 2)).decoded(), Point(x: 1, y: 2))
    #expect(throws: DecodingError.self) { try JSONValue.null.decoded(as: Point.self) }
  }
}
