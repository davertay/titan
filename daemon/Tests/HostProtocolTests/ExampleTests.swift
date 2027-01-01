import CustomDump
import Foundation
import HostProtocol
import JSONCoding
import Testing

@Suite
struct ExampleTests {
  @Test(arguments: try Example.all(in: .known))
  func known(example: Example) throws {
    let decoded = try example.decode()
    #expect(!decoded.hasUnknown)
    expectNoDifference(decoded.encoded, try JSONValue(parsing: example.data))
  }

  @Test(arguments: try Example.all(in: .unknown))
  func unknown(example: Example) throws {
    let decoded = try example.decode()
    #expect(decoded.hasUnknown)
    expectNoDifference(decoded.encoded, try JSONValue(parsing: example.data))
  }

  @Test(arguments: try Example.all(in: .invalid))
  func invalid(example: Example) throws {
    #expect(throws: Never.self, "The example must be valid JSON") {
      try JSONValue(parsing: example.data)
    }
    #expect(throws: DecodingError.self) {
      try example.decode()
    }
  }
}
