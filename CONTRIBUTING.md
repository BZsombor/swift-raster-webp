# Contributing

Thank you for helping to improve swift-raster-webp.

## Development

You need Swift 6.3 or later.

```bash
swift test
```

The conformance tests use the libwebp test corpus, which is not stored in this repository:

```bash
./Scripts/fetch-corpus.sh
swift test
```

Check the formatting before opening a pull request:

```bash
swift format lint --strict --recursive Package.swift Sources Tests Examples/Package.swift Examples/Sources
```

Check the public API for breaking changes, on macOS if you can, so that the CoreGraphics module is included:

```bash
./Scripts/check-api.sh origin/main
```

## Project rules

- The library has no external dependencies and does not import Foundation.
- Implement features from RFC 9649 and RFC 6386. Other implementations, such as libwebp and image-webp, are references only: you can learn from them and compare results, but do not copy, translate or port their code. See [ADR 0003](docs/adr/0003-implementation-sources.md).
- Every parser and decoder must treat its input as untrusted.
- Each use of `unsafe` needs a comment that proves its invariant and an entry in [docs/unsafe-audit.md](docs/unsafe-audit.md).
- Swift code in the README, the documentation and `SECURITY.md` needs a copy in `Tests/DocumentationTests`, so that it compiles. A test finds missing copies.
- Performance changes need a benchmark result in the pull request.

## Maintainer tools

The tools use the libwebp command-line programs as a reference.

Regenerate the unit test fixtures:

```bash
swift run --package-path Tools webp-tools fixtures Tests/RasterWebPCoreTests/Fixtures
swift run --package-path Tools webp-tools decoder-fixtures Tests/RasterWebPDecoderTests/Fixtures
swift run --package-path Tools webp-tools animation-fixtures Tests/RasterWebPDecoderTests/Fixtures
```

Regenerate the conformance data:

```bash
swift run --package-path Tools webp-tools golden .corpus/libwebp-test-data Tests/ConformanceTests/Golden/libwebp-test-data.tsv
swift run --package-path Tools webp-tools golden Tests/RasterWebPDecoderTests/Fixtures Tests/RasterWebPDecoderTests/Golden/fixtures.tsv
swift run --package-path Tools webp-tools animation-golden Tests/RasterWebPDecoderTests/Fixtures Tests/RasterWebPDecoderTests/Golden/animations.tsv
```

The animation tools compile `Tools/Oracle/anim-oracle.c`, which renders animations with libwebp's `WebPAnimDecoder`. They need a C compiler, `pkg-config` and the libwebp development files (`libwebpdemux`).

Compare the decoder with `dwebp` on random images:

```bash
swift run -c release --package-path Tools webp-tools differential 500
swift run -c release --package-path Tools webp-tools animation-differential 200
```

Check the encoder's files with libwebp's `dwebp` and `webpmux`, and on macOS with ImageIO. The first command encodes random images with random options, the second encodes them with loss, where `dwebp` must decode the same pixels as this package, the third encodes random animations with lossless and lossy frames, which `WebPAnimDecoder` renders, and the last every combination of metadata:

```bash
swift run -c release --package-path Tools webp-tools encoder-differential 500
swift run -c release --package-path Tools webp-tools lossy-encoder-differential 500
swift run -c release --package-path Tools webp-tools animation-encoder-differential 200
swift run -c release --package-path Tools webp-tools metadata-check
```

The encoder's determinism tests compare the hash of each encoded test file with a recorded value. A change that alters the encoder's choices changes them; the failure message gives the new value.

Compare decoding speed with `dwebp`:

```bash
swift run -c release --package-path Tools webp-tools speed image.webp
swift run -c release --package-path Tools webp-tools animation-speed animation.webp
```

The encoder is measured on a corpus of 147 icons, screenshots, photos and textures, mostly from the [QOI benchmark suite](https://qoiformat.org/benchmark/). The script downloads the 1.1 GB archive once, keeps only the chosen images with their license files in `.corpus/encoder/`, and deletes the archive. Then compare with libwebp's lossless encoder at its `cwebp -z` levels. The comparison compiles `Tools/Oracle/encoder-oracle.c`, so it needs the libwebp development files (`libwebpmux`), and it keeps libwebp's results in the cache file between runs. The third command compares animations put together from the same images, the fourth compares lossy files at equal quality, and the last one compares lossy animations:

```bash
./Scripts/fetch-encoder-corpus.sh
swift run -c release --package-path Tools webp-tools encoder-compare .corpus/encoder .corpus/encoder-results.tsv
swift run -c release --package-path Tools webp-tools animation-compare .corpus/encoder
swift run -c release --package-path Tools webp-tools lossy-compare .corpus/encoder
swift run -c release --package-path Tools webp-tools lossy-animation-compare .corpus/encoder
```

Fuzz for one minute. The targets are `container`, `decoder`, `vp8l`, `vp8`, `animation`, `encoder`, `animation-encoder` and `lossy-encoder`:

```bash
docker run --rm -v "$PWD:/work:ro" -w /work swift:6.3-noble Fuzz/run.sh decoder 60
```

Run the benchmarks:

```bash
cd Benchmarks && BENCHMARK_DISABLE_JEMALLOC=true swift package --disable-sandbox --allow-writing-to-package-directory benchmark
```

The steps of a release are in [docs/releasing.md](docs/releasing.md).

## License

Contributions are accepted under the [Apache License 2.0](LICENSE).
