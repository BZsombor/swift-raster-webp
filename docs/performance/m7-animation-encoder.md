# M7: animation encoder performance

Measured on an Apple M5 with macOS 27.3.1 and Swift 6.4.4, on one thread, in a release build. The reference is libwebp 1.6.0's `WebPAnimEncoder` with the settings of `img2webp -lossless -exact`, with and without `-min_size`, through `Tools/Oracle/lossless-oracle.c`, on the same machine and in the same run. `WebPAnimDecoder` renders every file of this package to exactly the encoded frames.

Each animation has ten frames of 40 milliseconds. They are put together from images of the [encoder corpus](m5-vp8l-encoder.md): a repeatable measure of typical changes between frames, not recordings. Real animations can give other results. Reproduce the tables with:

```bash
./Scripts/fetch-encoder-corpus.sh
swift run -c release --package-path Tools webp-tools animation-compare .corpus/encoder
```

The means are relative to `img2webp` without `-min_size`.

## Size

In bytes:

| Animation | `fast` | `balanced` | `best` | `img2webp` | `img2webp -min_size` |
|---|---:|---:|---:|---:|---:|
| Icon moving over a screenshot | 181426 | 173056 | 168150 | 169592 | 169592 |
| Two distant icons moving | 241934 | 233560 | 212590 | 216778 | 216778 |
| Scrolling page | 1614974 | 1530216 | 1491288 | 1634286 | 1494350 |
| Icon moving over a photo | 242096 | 233566 | 232778 | 232808 | 232808 |
| Panning over a photo | 1939904 | 1817394 | 1790358 | 1969794 | 1816278 |
| Photo with sensor noise | 1099254 | 1054832 | 950700 | 993888 | 993888 |
| Photo with scattered changes | 630962 | 598110 | 567822 | 592960 | 592960 |
| Icon moving, transparent | 59324 | 54304 | 53684 | 53324 | 53324 |
| Icon jumping, transparent | 59178 | 54796 | 54552 | 53824 | 53824 |
| Photo jumping, transparent | 230396 | 225722 | 224562 | 226500 | 226484 |
| Shaking sticker, transparent | 884584 | 753364 | 714084 | 707744 | 707730 |
| Nothing changes | 159302 | 151724 | 147270 | 147912 | 147912 |
| **Geometric mean** | 107.5% | 101.2% | 97.6% | 100.0% | 98.6% |

Where the whole canvas moves, leaving unchanged pixels transparent does not pay off, and the files are smaller than those of libwebp's default. They are larger where changes are scattered between many unchanged pixels, except at the `best` effort.

## Speed

The shortest of three runs, in milliseconds for all ten frames:

| Animation | `fast` | `balanced` | `best` | `img2webp` | `img2webp -min_size` |
|---|---:|---:|---:|---:|---:|
| Icon moving over a screenshot | 13.7 | 28.6 | 100.9 | 136.7 | 294.7 |
| Two distant icons moving | 29.7 | 58.1 | 385.8 | 464.0 | 1149.1 |
| Scrolling page | 74.5 | 191.5 | 846.1 | 1009.7 | 1829.0 |
| Icon moving over a photo | 9.8 | 23.7 | 79.0 | 187.6 | 384.7 |
| Panning over a photo | 49.2 | 115.0 | 529.7 | 1291.3 | 2336.6 |
| Photo with sensor noise | 42.0 | 86.6 | 579.8 | 479.1 | 1395.7 |
| Photo with scattered changes | 26.2 | 63.1 | 401.6 | 323.8 | 1365.0 |
| Icon moving, transparent | 5.2 | 10.6 | 28.1 | 54.1 | 121.2 |
| Icon jumping, transparent | 5.4 | 11.3 | 33.3 | 54.5 | 366.4 |
| Photo jumping, transparent | 10.9 | 27.7 | 102.5 | 164.4 | 567.5 |
| Shaking sticker, transparent | 58.7 | 172.0 | 993.2 | 860.3 | 1651.8 |
| Nothing changes | 12.1 | 23.4 | 73.9 | 89.9 | 90.3 |
| **Geometric mean** | 7.6% | 17.3% | 73.5% | 100.0% | 243.8% |

Comparing frames and choosing how to store them takes little of this. Ten frames of a camera that pans over a photo, where every pixel changes, take 9% longer at the `balanced` effort than the same ten images encoded one by one, 19% longer at `fast` and 31% longer at `best`, which tries more for both ways of storing a frame.

## Memory

The peak growth of the heap, the finished file included, in bytes per pixel of the canvas:

| Animation | `fast` | `balanced` | `best` | `img2webp` | `img2webp -min_size` |
|---|---:|---:|---:|---:|---:|
| Icon moving over a screenshot | 14.6 | 14.6 | 15.5 | 68.8 | 69.4 |
| Two distant icons moving | 14.6 | 14.6 | 15.5 | 85.4 | 85.4 |
| Scrolling page | 21.0 | 20.4 | 21.2 | 107.9 | 107.4 |
| Icon moving over a photo | 15.1 | 15.1 | 16.6 | 186.8 | 188.5 |
| Panning over a photo | 31.0 | 30.5 | 31.4 | 334.4 | 335.0 |
| Photo with sensor noise | 24.8 | 24.6 | 24.9 | 319.5 | 319.5 |
| Photo with scattered changes | 20.8 | 20.5 | 22.5 | 316.5 | 322.2 |
| Icon moving, transparent | 9.0 | 9.0 | 9.0 | 25.9 | 30.2 |
| Icon jumping, transparent | 9.0 | 9.0 | 9.0 | 25.8 | 158.4 |
| Photo jumping, transparent | 10.3 | 10.6 | 11.1 | 67.4 | 273.4 |
| Shaking sticker, transparent | 15.2 | 14.7 | 16.3 | 80.8 | 82.6 |
| Nothing changes | 14.6 | 14.6 | 15.5 | 68.8 | 68.8 |
| **Geometric mean** | 15.6% | 15.5% | 16.2% | 100.0% | 133.0% |

The encoder holds the canvas, a working copy of the frame and the encoded frames. Joining the frames into the file needs room for both for a moment.

## Still images

Separating the bitstream from the container left still images as they were: for four images, from 512 × 512 pixels to 24 megapixels, the files are identical to those of 1.0.0-rc.1, and time and peak memory differ by no more than the measurements vary. The largest image was measured at `fast` and `balanced` only.

## Binary size

A stripped program that uses the encoder grows by 18 KB on macOS, arm64, also when it encodes only still images. A program that uses only `RasterWebPDecoder` does not contain the encoder.
