/// Unit names written in a drawing's notes ("ALL DIMENSIONS IN INCHES"), for drawings whose header
/// has no unit (`$INSUNITS` 0). Looked at only in text values (group codes 1 and 3), as the pairs go by.
enum DXFUnitWords {
    /// Adds the units whose full names are words of `text`.
    static func scan(_ text: UnsafeBufferPointer<UInt8>, into found: inout Set<LengthUnit>) {
        var start = -1
        for i in 0...text.count {
            let byte = i < text.count ? text[i] | 0x20 : 0
            if byte >= 0x61 && byte <= 0x7A {
                if start < 0 { start = i }
            } else if start >= 0 {
                // "mm" and the like never match; only words long enough to be a unit's name get looked up.
                let length = i - start
                if length >= 4, length <= 11,
                   let unit = LengthUnit(plainName: String(decoding: UnsafeBufferPointer(rebasing: text[start..<i]), as: UTF8.self)) {
                    found.insert(unit)
                }
                start = -1
            }
        }
    }
}
