/// A coding key for an arbitrary object member name.
/// Generated structs with no fields use it, even if the current schema has none.
struct DynamicCodingKey: CodingKey {
  var stringValue: String
  var intValue: Int? { nil }

  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { nil }
}
