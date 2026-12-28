# ADR 0001: Separate decoder and encoder modules

**Status:** Accepted

## Context

Most applications only decode WebP, so encoder code should not reach their binaries. Swift modules are also optimization boundaries, which could slow down code that is split across them.

## Measurements

A throwaway prototype ran a VP8L-style literal loop with a bit reader. It used Swift 6.4.2 on an Apple M5, in release mode.

| Bit reader location | Throughput |
|---|---:|
| Same module as the loop | 421 million symbols/s |
| Other module, `@inlinable` | 422 million symbols/s |
| Other module, not inlinable | 244 million symbols/s |

A second prototype linked a decoder with about 400 unused stand-in encoder functions.

| Binary | Stripped size |
|---|---:|
| Decoder module only | 54,560 bytes |
| Decoder and unused encoder in one module | 154,624 bytes |

The linker did not remove the unused public code from the combined module.

## Decision

- Keep `RasterWebPCore`, a decoder module and an encoder module separate. The decoder and encoder targets are added with their milestones.
- `RasterWebP` re-exports the other modules for convenience.
- Hot loops stay inside one module, together with the primitives they call.
- `RasterWebPCore` holds what the decoder and the encoder share outside hot loops: public types such as `WebPPixelFormat` and `WebPImage`, and constant tables of the formats. Both codec modules re-export it. It is a product of the package only because SwiftPM's API check compares products.

## Shared primitives

The encoder needs the same pixel arithmetic as the decoder's inverse transforms, such as the 14 predictors. Moving those functions into `RasterWebPCore` and calling them from the decoder's predictor loop was measured with Swift 6.4.2 on an Apple M5, decoding an 11158 × 2156 lossless photo:

| Shared functions | Throughput |
|---|---:|
| Kept in the decoder module | 70 Mpx/s |
| `@inlinable package` in `RasterWebPCore` | 57 Mpx/s |
| `@inlinable public` in `RasterWebPCore` | 62 Mpx/s |

The `package` functions were called out of line, despite `@inlinable` and `@inline(always)`. The `public` ones were inlined, and still slower. Each codec module therefore keeps its own copy of the small, specified formulas that its hot loops use. Tables are shared: the decoder copies a shared table into a local before its loop.

## Consequences

Decoder-only applications stay smaller. A few short formulas from the specification exist in both codec modules. The encoder's tests decode its output with the decoder, so the two copies cannot drift apart unnoticed.
