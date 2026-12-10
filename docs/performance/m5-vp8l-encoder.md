# M5: lossless encoder performance

Measured on an Apple M5 with Swift 6.4.2, on one thread, in a release build. The reference is libwebp 1.6.0's lossless encoder at the `cwebp -z` presets 0, 1, 3, 6 and 9, with `exact`, through `Tools/Oracle/lossless-oracle.c`. `-z 6` is the default of `cwebp -lossless`.

## Method

The corpus has 147 images and 126 megapixels: icons, screenshots, photos and game textures, mostly from the [QOI benchmark suite](https://qoiformat.org/benchmark/), and one 24-megapixel photo from the libwebp test corpus. `Scripts/fetch-encoder-corpus.sh` builds it, and `webp-tools encoder-compare` measures it (see [CONTRIBUTING.md](../../CONTRIBUTING.md)).

Both encoders run in a process of their own for every image and start from the same RGBA pixels in memory, so reading files is not measured. Speed is all pixels divided by all encoding time, with the shortest of three runs per image. Memory is the peak growth of the heap during the first run, sampled every 100 µs, and includes the output. Every file this package writes is decoded with libwebp and must give back the image.

Repeated runs of the same code differ by up to about 4% in speed.

## All images

| Encoder | Size | Share of `-z 6` | Speed | Heap growth, 24 Mpx photo |
|---|---:|---:|---:|---:|
| libwebp `-z 0` | 99.5 MB | 116.7% | 52.4 Mpx/s | 23.3 B/px |
| libwebp `-z 1` | 88.4 MB | 103.6% | 10.0 Mpx/s | 30.8 B/px |
| libwebp `-z 3` | 85.7 MB | 100.5% | 5.8 Mpx/s | 30.8 B/px |
| libwebp `-z 6` | 85.3 MB | 100.0% | 4.2 Mpx/s | 30.3 B/px |
| libwebp `-z 9` | 84.0 MB | 98.5% | 0.28 Mpx/s | 55.3 B/px |
| `fast` | 90.6 MB | 106.2% | 39.2 Mpx/s | 5.4 B/px |
| `balanced` | 85.6 MB | 100.4% | 14.5 Mpx/s | 5.5 B/px |
| `best` | 83.2 MB | 97.6% | 3.8 Mpx/s | 5.4 B/px |

Sizes are in megabytes of 10^6 bytes. `balanced` writes files about as small as `-z 6` at 3.5 times its speed, and `best` writes smaller files than `-z 9` at 14 times its speed. `fast` is about four times as fast as `-z 1` with files 2.5% larger; libwebp's `-z 0` is faster still, with files 10% larger than `fast`'s.

## Size by category

Share of the size of `-z 6`; smaller is better.

| Category | Images | Mpx | `-z 1` | `-z 9` | `fast` | `balanced` | `best` |
|---|---:|---:|---:|---:|---:|---:|---:|
| icon_512 | 20 | 5.2 | 118.2% | 95.0% | 128.0% | 114.9% | 105.0% |
| icon_64 | 20 | 0.1 | 112.2% | 99.7% | 110.4% | 104.1% | 102.7% |
| photo_kodak | 12 | 4.7 | 103.5% | 98.8% | 102.0% | 99.0% | 97.7% |
| photo_large | 1 | 24.1 | 100.5% | 99.9% | 102.4% | 97.8% | 95.7% |
| photo_wikipedia | 12 | 13.3 | 102.1% | 97.3% | 109.7% | 99.9% | 97.8% |
| screenshot_game | 20 | 10.7 | 111.6% | 95.0% | 107.4% | 103.1% | 96.7% |
| screenshot_web | 8 | 43.6 | 109.7% | 98.1% | 111.8% | 106.1% | 97.5% |
| textures_photo | 8 | 8.4 | 104.6% | 99.2% | 100.9% | 98.4% | 97.9% |
| textures_pk | 20 | 0.8 | 108.4% | 96.2% | 113.2% | 102.8% | 100.1% |
| textures_pk01 | 8 | 0.9 | 112.1% | 91.9% | 106.0% | 102.6% | 93.2% |
| textures_pk02 | 8 | 2.2 | 103.1% | 98.5% | 116.4% | 101.7% | 99.4% |
| textures_plants | 10 | 12.2 | 103.1% | 97.9% | 108.5% | 104.6% | 102.8% |

libwebp is better on icons: `balanced` writes 512-pixel icons 15% larger than `-z 6`, and even `best` is 5% larger. On photos `balanced` is already smaller than `-z 6`.

## Speed by category

Megapixels per second.

| Category | `-z 0` | `-z 1` | `-z 6` | `fast` | `balanced` | `best` |
|---|---:|---:|---:|---:|---:|---:|
| icon_512 | 61.2 | 12.6 | 4.0 | 44.7 | 16.5 | 4.2 |
| icon_64 | 16.4 | 5.3 | 0.56 | 12.4 | 3.2 | 0.83 |
| photo_kodak | 38.1 | 11.0 | 2.7 | 29.5 | 11.5 | 3.0 |
| photo_large | 34.5 | 7.5 | 3.3 | 27.9 | 11.3 | 2.6 |
| photo_wikipedia | 45.0 | 9.7 | 4.1 | 33.2 | 12.3 | 3.1 |
| screenshot_game | 53.8 | 12.1 | 4.4 | 44.3 | 16.0 | 3.8 |
| screenshot_web | 84.7 | 10.6 | 5.2 | 57.2 | 19.2 | 6.0 |
| textures_photo | 42.1 | 10.6 | 4.0 | 33.2 | 12.0 | 3.0 |
| textures_pk | 20.5 | 14.5 | 6.2 | 24.6 | 10.7 | 2.8 |
| textures_pk01 | 36.6 | 15.0 | 1.9 | 34.7 | 13.2 | 4.1 |
| textures_pk02 | 37.1 | 10.5 | 2.2 | 29.6 | 11.1 | 2.9 |
| textures_plants | 75.0 | 12.1 | 5.5 | 43.0 | 16.0 | 4.4 |

The milestone targets were at least twice the speed of `-z 6` in every category for `balanced`, which holds except for the small `textures_pk` images (10.7 against 12.4 Mpx/s), and the speed of `-z 0` for `fast`, which was lowered to 39 Mpx/s in all: within 106.7% of the size of `-z 6`, the measurements showed no way to reach `-z 0`.

## Memory

The encoder holds one working copy of the image (4 bytes per pixel), the hash chains (at most 4 MB), the parse (4 bytes per copy and 1 bit per pixel) and the output, which is allocated once at its exact size. On the 24-megapixel photo the heap grows by 5.4 to 5.5 bytes per pixel at every level, against 30.3 for `-z 6`; without the output it is 4.2 to 4.4. On every image of the corpus the growth stays below 10 bytes per pixel plus 1 MiB, at most 97.9% of that limit.

## Binary size

Measured as in [M3](m3-vp8-decoder.md): statically linked, stripped programs built with Swift 6.3 on Linux aarch64.

| Program | Code (`.text`) | Stripped program |
|---|---:|---:|
| Encodes one image, against one that only prints | +151 KB | +264 KB |
| Decodes one image, against the same program from 0.4.0 | +1.1 KB | +0 KB |

The target for the encoder was 150 KB. The rest of the program's growth is Swift metadata, unwind tables and padding, since the linker aligns segments to 64 KB. The predictor's kernels are specialized for each of the 14 modes, which is where the code could shrink if size mattered more than speed. A program that only decodes does not contain the encoder, and decodes as fast as with 0.4.0: 66–68 Mpx/s lossless and 103–105 Mpx/s at `-q 75` on the 24-megapixel photo.
