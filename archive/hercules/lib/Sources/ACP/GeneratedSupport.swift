// Handwritten helpers the generated ACP types (`Generated/ACPTypes.swift`) call into. They implement
// the schema's tolerant-decoding annotations so an agent sending one bad field or list item doesn't
// fail a whole message.

/// Decodes one array element, recording `nil` instead of throwing when the element is invalid — the
/// schema's `x-deserialize-skip-invalid-items`.
struct LossyElement<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: any Decoder) throws {
        value = try? Element(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// Decodes an optional array, dropping elements that fail to decode.
    func decodeLossyArrayIfPresent<Element: Decodable>(
        _ type: [Element].Type, forKey key: Key
    ) throws -> [Element]? {
        try decodeIfPresent([LossyElement<Element>].self, forKey: key)?.compactMap(\.value)
    }
}
