// Tables of the VP8L format, RFC 9649 section 3, which the decoder and the encoder share.
//
// The pixel arithmetic of the transforms is not shared: called across the module boundary, it
// made lossless decoding 11 to 19 percent slower, so each module keeps its own copy (ADR 0001).

// The tables are Copyright (c) 2024 IETF Trust and the persons identified as authors of the code. All
// rights reserved. Their Revised BSD License is in THIRD_PARTY_NOTICES.md.

/// Constant tables of the VP8L format.
package enum LosslessTables {
    /// The order in which the code lengths of the code length code are stored.
    ///
    /// The values come from RFC 9649, section 3.7.2.1.2.
    package static let codeLengthCodeOrder = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]

    /// The neighboring pixel offsets for distance codes 1 through 120, as `(x, y)` pairs.
    ///
    /// The values come from RFC 9649, section 3.6.2.2.1, figure 20.
    package static let distanceOffsets: [Int8] = [
        0, 1, 1, 0, 1, 1, -1, 1, 0, 2, 2, 0, 1, 2, -1, 2,
        2, 1, -2, 1, 2, 2, -2, 2, 0, 3, 3, 0, 1, 3, -1, 3,
        3, 1, -3, 1, 2, 3, -2, 3, 3, 2, -3, 2, 0, 4, 4, 0,
        1, 4, -1, 4, 4, 1, -4, 1, 3, 3, -3, 3, 2, 4, -2, 4,
        4, 2, -4, 2, 0, 5, 3, 4, -3, 4, 4, 3, -4, 3, 5, 0,
        1, 5, -1, 5, 5, 1, -5, 1, 2, 5, -2, 5, 5, 2, -5, 2,
        4, 4, -4, 4, 3, 5, -3, 5, 5, 3, -5, 3, 0, 6, 6, 0,
        1, 6, -1, 6, 6, 1, -6, 1, 2, 6, -2, 6, 6, 2, -6, 2,
        4, 5, -4, 5, 5, 4, -5, 4, 3, 6, -3, 6, 6, 3, -6, 3,
        0, 7, 7, 0, 1, 7, -1, 7, 5, 5, -5, 5, 7, 1, -7, 1,
        4, 6, -4, 6, 6, 4, -6, 4, 2, 7, -2, 7, 7, 2, -7, 2,
        3, 7, -3, 7, 7, 3, -7, 3, 5, 6, -5, 6, 6, 5, -6, 5,
        8, 0, 4, 7, -4, 7, 7, 4, -7, 4, 8, 1, 8, 2, 6, 6,
        -6, 6, 8, 3, 5, 7, -5, 7, 7, 5, -7, 5, 8, 4, 6, 7,
        -6, 7, 7, 6, -7, 6, 8, 5, 7, 7, -7, 7, 8, 6, 8, 7,
    ]
}
