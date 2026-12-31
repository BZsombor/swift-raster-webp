# M7: lossy encoder performance

Measured on an Apple M5 with macOS 27.3.1 and Swift 6.4.4, on one thread, in a release build. The reference is libwebp 1.6.0 with its default settings for lossy files, at the methods 4, which is the default of `cwebp`, and 6, the slowest, through `Tools/Oracle/encoder-oracle.c`, on the same machine and in the same run. The images are the photos, web pages and icons of the [encoder corpus](m5-vp8l-encoder.md). Reproduce the tables with:

```bash
./Scripts/fetch-encoder-corpus.sh
swift run -c release --package-path Tools webp-tools lossy-compare .corpus/encoder
swift run -c release --package-path Tools webp-tools lossy-compare .corpus/encoder icon_512 icon_64
```

## Size at equal quality

Two encoders cannot be compared at the same quality number, because each gives it another meaning. Every image is encoded at the qualities 30, 50, 75 and 90 instead, libwebp decodes all files, and the sizes are compared where the decoded images are equally close to the original. Closeness has three measures, because encoders can trade one for another: the peak signal-to-noise ratio (PSNR) of the RGB values, the PSNR of the brightness (luma), and the structural similarity (SSIM) of the brightness, which is nearer to what people see. Negative numbers mean smaller files than those of `-m 4`, in the order RGB PSNR / luma PSNR / luma SSIM:

| Category | `fast` | `balanced` | `best` | `-m 4` | `-m 6` |
|---|---:|---:|---:|---:|---:|
| Photos, Kodak | +0.9% / −0.0% / +0.4% | −2.2% / −4.1% / −2.9% | −3.3% / −6.5% / −4.4% | 0 / 0 / 0 | −2.6% / −2.0% / −0.6% |
| Photos, Wikipedia | +0.5% / +0.4% / +0.2% | −2.4% / −3.7% / −3.0% | −3.4% / −6.3% / −5.2% | 0 / 0 / 0 | −3.0% / −2.2% / −0.6% |
| Web pages | +3.3% / +2.1% / −4.7% | +1.1% / −0.7% / −7.0% | +0.2% / −2.4% / −8.1% | 0 / 0 / 0 | −1.4% / −1.3% / −0.1% |
| Icons, 512 × 512, with alpha | +0.5% / +0.1% / +3.7% | −5.5% / −6.1% / −2.8% | −10.9% / −11.3% / −8.8% | 0 / 0 / 0 | −3.3% / −2.1% / −2.9% |
| Icons, 64 × 64, with alpha | −0.9% / +0.3% / +1.4% | −3.2% / −2.2% / −1.3% | −4.6% / −4.0% / −3.3% | 0 / 0 / 0 | −1.8% / −1.3% / −1.0% |

On web pages, whose text has strong colors, libwebp is better by the RGB PSNR.

The constants of the encoder were tuned on half of the photos and some of the web pages, which are part of the tables. The photos that were left out differ from the tuned ones by about 1 percentage point, in both directions. The two web pages that were left out are up to 3.5 points less favorable, but they are only two.

These are averages of automatic measures, not a test with viewers.

## The quality number

The quality has about the same meaning as in libwebp. Total size and mean SSIM, in decibels, at quality 75:

| Category | `fast` | `balanced` | `best` | `-m 4` | `-m 6` |
|---|---:|---:|---:|---:|---:|
| Photos, Kodak | 575 KB, 13.70 | 577 KB, 13.89 | 551 KB, 13.71 | 574 KB, 13.74 | 542 KB, 13.46 |
| Photos, Wikipedia | 1508 KB, 14.03 | 1512 KB, 14.19 | 1430 KB, 14.01 | 1505 KB, 14.05 | 1416 KB, 13.77 |
| Web pages | 2275 KB, 23.14 | 2262 KB, 23.27 | 2158 KB, 23.02 | 2292 KB, 22.72 | 2229 KB, 22.43 |

Between the qualities 5 and 95, the photos of the `fast` and `balanced` efforts have within 2% of the size of `-m 4`.

## Alpha

The alpha channel is always stored without loss. The size of the alpha channels alone, compared with `-m 4`:

| Category | `fast` | `balanced` | `best` | `-m 6` |
|---|---:|---:|---:|---:|
| Icons, 512 × 512 | +9.0% | −1.1% | −10.3% | −8.4% |
| Icons, 64 × 64 | +0.9% | −0.4% | −2.5% | −2.8% |

## Speed

At quality 75, the shortest of three runs, in megapixels per second:

| Category | `fast` | `balanced` | `best` | `-m 4` | `-m 6` |
|---|---:|---:|---:|---:|---:|
| Photos, Kodak | 43.1 | 30.8 | 17.4 | 20.4 | 9.6 |
| Photos, Wikipedia | 51.3 | 34.5 | 18.8 | 21.3 | 10.6 |
| Web pages | 80.7 | 60.9 | 37.3 | 32.7 | 19.8 |
| Icons, 512 × 512, with alpha | 22.3 | 14.2 | 1.3 | 9.7 | 0.1 |
| Icons, 64 × 64, with alpha | 3.6 | 2.6 | 1.0 | 2.8 | 0.1 |
| One 24 Mpx photo, `bryce.webp` | 46.5 | 17.3 | 8.7 | 19.1 | 8.8 |

The large photo has fine detail everywhere and is less favorable: `balanced` and `best` are slightly slower than `-m 4` and `-m 6` there. At quality 90, they encode it at 15.1 and 7.0 megapixels per second, and `-m 4` and `-m 6` at 5.6 and 2.1.

## Memory

The peak growth of the heap at quality 75, the finished file included, in bytes per pixel:

| Category | `fast` | `balanced` | `best` | `-m 4` | `-m 6` |
|---|---:|---:|---:|---:|---:|
| Photos, Kodak | 1.19 | 1.20 | 1.13 | 4.43 | 4.33 |
| Photos, Wikipedia | 0.95 | 0.91 | 0.92 | 4.10 | 4.00 |
| Web pages | 0.32 | 0.33 | 0.33 | 2.96 | 2.93 |
| Icons, 512 × 512, with alpha | 11.7 | 11.7 | 11.7 | 29.4 | 88.5 |
| One 24 Mpx photo, `bryce.webp` | 0.90 | 0.90 | 1.00 | 4.46 | 4.46 |

The encoder keeps the levels of the whole image in a compact form, and converts the pixels one row of macroblocks at a time. An image with transparency needs more, because its alpha channel is a lossless image of its own: 4.6 bytes per pixel for the large photo with an alpha gradient, and 17.7 with `-m 4`.

## Binary size

A program on macOS, arm64, that uses the encoder grows by about 77 KB of code, also when it encodes only without loss. A program that uses only `RasterWebPDecoder` does not contain the encoder.

## The other encoders and the decoder

Lossless files are identical to those before this change, and their encoding time is the same within the variation of the measurement.
