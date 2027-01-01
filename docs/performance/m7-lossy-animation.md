# M7: lossy animation performance

Measured on an Apple M5 with macOS 27.3.1 and Swift 6.4.4, on one thread, in a release build. The reference is libwebp 1.6.0's `WebPAnimEncoder` with the settings of `img2webp -lossy`, through `Tools/Oracle/encoder-oracle.c`, on the same machine and in the same run. libwebp's `WebPAnimDecoder` renders every file to the same pixels as this package's decoder.

Each of the 21 animations has ten frames of 40 milliseconds. They are put together from images of the [encoder corpus](m5-vp8l-encoder.md), twelve of them the same as for [lossless frames](m7-animation-encoder.md): a repeatable measure of typical changes, not recordings. The encoder's rules were chosen with these animations, so real ones can give other results. Reproduce the tables with:

```bash
./Scripts/fetch-encoder-corpus.sh
swift run -c release --package-path Tools webp-tools lossy-animation-compare .corpus/encoder
```

## Size and quality

At the `balanced` effort. Size is relative to `img2webp`, as a geometric mean, and quality is the average difference in decibels, where more is better: the PSNR of the colors over gray, and the structural similarity (SSIM) of the luma.

| Animations | Quality 50 | Quality 75 | Quality 95 |
|---|---:|---:|---:|
| All 21 | 99.5%, +0.6, +0.6 | 89.1%, +0.4, +0.6 | 81.5%, +0.2, +0.4 |
| 5 with camera noise | 69.5%, +0.3, +0.1 | 47.6%, +0.3, 0.0 | 34.6%, +0.1, −0.7 |
| 2 with faint changes | 282.9%, +1.3, +0.7 | 205.2%, +0.8, +0.8 | 121.3%, +0.5, +0.7 |
| The other 14 | 97.4%, +0.6, +0.7 | 98.9%, +0.4, +0.8 | 104.5%, +0.1, +0.8 |

The average over all animations depends on how many noisy ones there are, so the last row says more about typical content. Even there, the two distant icons alone make the difference: without them, the files are as large as those of `img2webp` at quality 50, 1.4% larger at quality 75 and 6.6% larger at quality 95. All of this compares files at the same quality number, not at the same measured quality.

The two encoders disagree in two cases:

- **Noise.** Both leave out weak noise. libwebp stores the whole frame as soon as single pixels change too much, while this package looks at the average of a cell. The noise then stands still, which at quality 95 is less similar to a noisy original.
- **Faint changes.** libwebp never shows the faint highlight at quality 50 and 75, and skips more steps of the slow brightening. This package stores both, in files that are up to four times as large.

At the same quality number, files of ordinary content are up to 5% larger at quality 75 and up to 9% larger at quality 95, with mostly better measures of quality.

### Quality 50

| Animation | Bytes | `img2webp` | Difference | PSNR | `img2webp` | SSIM | `img2webp` |
|---|---:|---:|---:|---:|---:|---:|---:|
| Icon moving over a screenshot | 25052 | 25594 | -2.1% | 33.18 | 32.97 | 17.45 | 16.58 |
| Two distant icons moving | 35352 | 50820 | -30.4% | 32.95 | 32.72 | 17.34 | 16.18 |
| Scrolling page | 204408 | 207818 | -1.6% | 33.23 | 32.47 | 17.41 | 15.66 |
| Icon moving over a photo | 31184 | 31670 | -1.5% | 31.70 | 31.38 | 11.88 | 11.94 |
| Panning over a photo | 204316 | 203496 | +0.4% | 31.38 | 30.91 | 14.73 | 14.30 |
| Photo with sensor noise | 18594 | 18162 | +2.4% | 31.96 | 31.60 | 11.75 | 11.70 |
| Photo with scattered changes | 288378 | 286858 | +0.5% | 24.10 | 23.95 | 13.38 | 13.19 |
| Icon moving, transparent | 18854 | 18684 | +0.9% | 42.61 | 42.47 | 34.01 | 33.39 |
| Icon jumping, transparent | 19016 | 18682 | +1.8% | 42.85 | 42.55 | 33.96 | 33.69 |
| Photo jumping, transparent | 24412 | 24472 | -0.2% | 40.80 | 40.33 | 20.04 | 20.04 |
| Shaking sticker, transparent | 208616 | 210844 | -1.1% | 36.34 | 35.81 | 20.67 | 19.76 |
| Nothing changes | 20576 | 20000 | +2.9% | 33.27 | 33.06 | 17.44 | 16.64 |
| Handheld camera | 170644 | 173624 | -1.7% | 31.41 | 31.24 | 14.48 | 14.16 |
| Crossfade | 131038 | 130610 | +0.3% | 32.69 | 29.12 | 12.37 | 10.41 |
| Slow brightening | 79348 | 19616 | +304.5% | 31.35 | 29.27 | 14.55 | 14.10 |
| Object, uniform noise of 2 | 27658 | 26192 | +5.6% | 31.24 | 30.86 | 14.29 | 14.05 |
| Object, normal noise of 1.5 | 27656 | 27136 | +1.9% | 31.23 | 30.82 | 14.29 | 13.96 |
| Object, normal noise of 3.0 | 27908 | 191512 | -85.4% | 30.55 | 30.37 | 13.42 | 13.47 |
| Object, normal noise of 5.0 | 204174 | 202434 | +0.9% | 29.89 | 29.55 | 12.84 | 12.73 |
| Typing | 21084 | 20850 | +1.1% | 33.26 | 33.05 | 17.37 | 16.61 |
| Faint highlight of 5 levels | 39672 | 20056 | +97.8% | 33.22 | 32.80 | 17.23 | 16.32 |
| **Mean** | | | -0.5% | | +0.57 | | +0.57 | |

### Quality 75

| Animation | Bytes | `img2webp` | Difference | PSNR | `img2webp` | SSIM | `img2webp` |
|---|---:|---:|---:|---:|---:|---:|---:|
| Icon moving over a screenshot | 31566 | 31894 | -1.0% | 34.61 | 34.32 | 19.30 | 17.60 |
| Two distant icons moving | 45242 | 62708 | -27.9% | 34.42 | 34.16 | 19.25 | 17.52 |
| Scrolling page | 259960 | 258346 | +0.6% | 34.78 | 34.47 | 19.26 | 18.05 |
| Icon moving over a photo | 42176 | 42024 | +0.4% | 33.95 | 33.61 | 14.47 | 14.40 |
| Panning over a photo | 270546 | 265228 | +2.0% | 33.49 | 33.01 | 16.97 | 16.66 |
| Photo with sensor noise | 25766 | 24786 | +4.0% | 34.37 | 33.88 | 14.31 | 14.08 |
| Photo with scattered changes | 389768 | 386338 | +0.9% | 24.65 | 24.54 | 16.23 | 16.08 |
| Icon moving, transparent | 21094 | 20444 | +3.2% | 43.53 | 43.23 | 35.94 | 35.64 |
| Icon jumping, transparent | 21408 | 20808 | +2.9% | 43.66 | 43.52 | 36.45 | 35.66 |
| Photo jumping, transparent | 33506 | 33410 | +0.3% | 42.92 | 42.53 | 22.22 | 22.23 |
| Shaking sticker, transparent | 237704 | 235524 | +0.9% | 37.67 | 36.45 | 22.52 | 20.60 |
| Nothing changes | 26066 | 24780 | +5.2% | 34.75 | 34.45 | 19.35 | 18.25 |
| Handheld camera | 228512 | 232922 | -1.9% | 33.45 | 33.33 | 16.63 | 16.56 |
| Crossfade | 180630 | 178922 | +1.0% | 34.70 | 34.08 | 14.36 | 14.02 |
| Slow brightening | 104976 | 51318 | +104.6% | 33.36 | 32.29 | 16.83 | 16.44 |
| Object, uniform noise of 2 | 36182 | 33642 | +7.6% | 33.20 | 32.78 | 16.31 | 16.08 |
| Object, normal noise of 1.5 | 36210 | 238660 | -84.8% | 33.14 | 32.79 | 16.25 | 16.04 |
| Object, normal noise of 3.0 | 36574 | 259002 | -85.9% | 32.15 | 32.20 | 14.89 | 15.47 |
| Object, normal noise of 5.0 | 279380 | 273782 | +2.0% | 31.30 | 30.99 | 14.63 | 14.63 |
| Typing | 26690 | 25746 | +3.7% | 34.73 | 34.48 | 19.28 | 18.28 |
| Faint highlight of 5 levels | 51058 | 24812 | +105.8% | 34.72 | 34.14 | 19.07 | 17.94 |
| **Mean** | | | -10.9% | | +0.40 | | +0.59 | |

### Quality 95

| Animation | Bytes | `img2webp` | Difference | PSNR | `img2webp` | SSIM | `img2webp` |
|---|---:|---:|---:|---:|---:|---:|---:|
| Icon moving over a screenshot | 70002 | 68414 | +2.3% | 37.62 | 37.55 | 25.96 | 25.25 |
| Two distant icons moving | 91320 | 112224 | -18.6% | 37.36 | 37.32 | 25.87 | 25.19 |
| Scrolling page | 572702 | 548842 | +4.3% | 37.89 | 37.83 | 25.70 | 24.92 |
| Icon moving over a photo | 99828 | 91606 | +9.0% | 40.31 | 40.09 | 24.74 | 24.26 |
| Panning over a photo | 645018 | 597890 | +7.9% | 39.81 | 39.36 | 25.71 | 25.10 |
| Photo with sensor noise | 60172 | 324654 | -81.5% | 41.86 | 41.13 | 23.16 | 22.92 |
| Photo with scattered changes | 860470 | 802298 | +7.3% | 25.37 | 25.34 | 27.43 | 26.78 |
| Icon moving, transparent | 32804 | 30044 | +9.2% | 44.65 | 44.64 | 45.34 | 44.28 |
| Icon jumping, transparent | 33078 | 30456 | +8.6% | 44.82 | 44.84 | 45.55 | 44.45 |
| Photo jumping, transparent | 86502 | 81200 | +6.5% | 50.66 | 50.37 | 32.25 | 31.28 |
| Shaking sticker, transparent | 408882 | 385624 | +6.0% | 39.99 | 39.92 | 28.02 | 27.07 |
| Nothing changes | 57330 | 53706 | +6.7% | 37.78 | 37.70 | 25.94 | 25.23 |
| Handheld camera | 602326 | 562346 | +7.1% | 39.77 | 39.46 | 25.38 | 24.73 |
| Crossfade | 496804 | 475718 | +4.4% | 41.39 | 41.15 | 22.60 | 22.04 |
| Slow brightening | 314764 | 236918 | +32.9% | 39.59 | 38.77 | 25.39 | 24.76 |
| Object, uniform noise of 2 | 88116 | 593108 | -85.1% | 38.37 | 38.60 | 22.07 | 24.37 |
| Object, normal noise of 1.5 | 89850 | 594516 | -84.9% | 38.02 | 38.47 | 21.65 | 24.35 |
| Object, normal noise of 3.0 | 685130 | 627266 | +9.2% | 37.10 | 36.78 | 25.02 | 24.33 |
| Object, normal noise of 5.0 | 735888 | 675590 | +8.9% | 34.60 | 34.40 | 25.38 | 24.64 |
| Typing | 58696 | 55176 | +6.4% | 37.75 | 37.68 | 25.93 | 25.22 |
| Faint highlight of 5 levels | 118204 | 106684 | +10.8% | 37.77 | 37.70 | 25.86 | 25.13 |
| **Mean** | | | -18.5% | | +0.16 | | +0.41 | |

## Speed and memory

At quality 75: the shortest of three runs in milliseconds for all ten frames, and the peak growth of the heap in bytes per pixel of the canvas, the finished file included.

| Animation | `fast` | `balanced` | `best` | `img2webp` |
|---|---:|---:|---:|---:|
| Icon moving over a screenshot | 12, 9.2 | 15, 9.2 | 25, 9.2 | 20, 20.4 |
| Two distant icons moving | 46, 17.1 | 53, 17.1 | 110, 22.1 | 66, 29.7 |
| Scrolling page | 51, 10.9 | 68, 10.9 | 117, 10.9 | 122, 34.0 |
| Icon moving over a photo | 10, 10.4 | 13, 10.4 | 24, 11.0 | 13, 26.7 |
| Panning over a photo | 35, 13.9 | 50, 14.3 | 97, 14.3 | 81, 41.6 |
| Photo with sensor noise | 9, 10.2 | 11, 10.2 | 15, 10.2 | 9, 22.8 |
| Photo with scattered changes | 41, 14.7 | 56, 14.8 | 120, 14.7 | 87, 36.3 |
| Icon moving, transparent | 10, 10.1 | 12, 10.1 | 30, 10.2 | 9, 26.1 |
| Icon jumping, transparent | 10, 10.1 | 12, 10.1 | 31, 10.2 | 9, 26.2 |
| Photo jumping, transparent | 12, 10.1 | 15, 10.6 | 33, 12.9 | 14, 27.7 |
| Shaking sticker, transparent | 142, 18.1 | 242, 17.9 | 1271, 18.0 | 306, 43.0 |
| Nothing changes | 11, 9.1 | 13, 9.1 | 16, 9.1 | 14, 20.4 |
| Handheld camera | 38, 22.4 | 55, 22.5 | 139, 28.2 | 81, 40.4 |
| Crossfade | 31, 12.3 | 44, 12.3 | 81, 12.0 | 73, 39.5 |
| Slow brightening | 16, 11.4 | 22, 11.4 | 40, 11.4 | 16, 23.3 |
| Object, uniform noise of 2 | 9, 10.2 | 11, 10.2 | 17, 10.2 | 13, 22.8 |
| Object, normal noise of 1.5 | 10, 10.2 | 12, 10.3 | 17, 10.2 | 80, 40.7 |
| Object, normal noise of 3.0 | 14, 14.7 | 17, 15.0 | 39, 20.2 | 78, 25.1 |
| Object, normal noise of 5.0 | 36, 13.9 | 50, 13.9 | 103, 13.9 | 82, 25.4 |
| Typing | 11, 9.1 | 13, 9.1 | 17, 9.1 | 17, 20.4 |
| Faint highlight of 5 levels | 15, 9.1 | 18, 9.1 | 27, 9.1 | 13, 20.4 |

As geometric means, `fast` takes 58% of the time of `img2webp`, `balanced` 75% and `best` 144%, and all of them need between 42% and 44% of its memory. The sticker is much slower at `best`, where most of the time goes into its translucent edges.

Finding the changes of a frame takes 3.7 nanoseconds per pixel, about 12% of the time in which a frame is encoded whose every pixel changes. This was measured with a noisy photo of 3 megapixels.

## Lossless animations

Their files are the same as before, and encoding them takes the same time within the variation of the measurements.

## Binary size

The code of a program that uses the encoder grows by 11.6 KB on macOS, arm64, also when it appends no lossy frame. A program that uses only `RasterWebPDecoder` does not contain the encoder.
