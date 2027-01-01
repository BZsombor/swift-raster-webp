# M7: incremental decoder performance

Measured on an Apple M5 with Swift 6.4.4 and macOS 27.3.1, on one thread, in a release build. The reference is the `WebPIDecoder` of libwebp 1.6.0, through `Tools/Oracle/incremental-oracle.c`, on the same machine. The images are two photos from the Kodak set, a larger photo, two screenshots, two translucent icons and `bryce.webp` from the libwebp test corpus (24 megapixels), each as a lossless and as a lossy file with quality 75.

## Time

`webp-tools incremental-speed 65536` passes a file in steps of 64 KB, requests one image at the end and compares the time with decoding the file at once. The times are the best of five runs.

| File | Lossless | libwebp | Lossy | libwebp |
|---|---:|---:|---:|---:|
| `kodim05` | 0.92× | 1.08× | 0.86× | 0.97× |
| `kodim13` | 0.93× | 1.03× | 0.87× | 1.00× |
| Larger photo | 1.03× | 1.09× | 1.00× | 0.98× |
| Screenshot 1 | 1.06× | 1.02× | 1.04× | 1.01× |
| Screenshot 2 | 1.06× | 1.04× | 1.02× | 1.00× |
| Icon 1 | 0.91× | 0.98× | 0.88× | 0.99× |
| Icon 2 | 0.94× | 1.00× | 0.87× | 1.01× |
| `bryce` | 1.14× | 1.51× | 1.01× | 0.99× |

Each column is relative to the same decoder's own time at once, so the columns do not compare the two decoders with each other. In absolute time, libwebp is faster for all of these files except the lossless `bryce`, where both take the same. Why small images take less time in steps than at once was not examined.

Steps of 1400 bytes, about the size of a network packet, cost more for lossless images:

| File | Lossless | libwebp | Lossy | libwebp |
|---|---:|---:|---:|---:|
| `kodim13` | 1.42× | 2.89× | 0.94× | 1.02× |
| Screenshot 1 | 1.29× | 1.75× | 1.04× | 1.02× |
| Icon 1 | 1.08× | 1.35× | 0.94× | 0.97× |

## Visible rows

The percentage of the rows that are decoded when a part of the file is there, in steps of 1%:

| File | 10% | 25% | 50% | 75% | 90% |
|---|---:|---:|---:|---:|---:|
| `kodim05`, lossless | 11 | 25 | 48 | 73 | 89 |
| The same with libwebp | 0 | 22 | 47 | 72 | 88 |
| Screenshot 1, lossless | 11 | 27 | 55 | 67 | 85 |
| The same with libwebp | 0 | 27 | 55 | 67 | 84 |
| `kodim05`, lossy | 0 | 14 | 42 | 70 | 86 |
| The same with libwebp | 0 | 14 | 42 | 70 | 86 |
| Icon 1, lossy | 0 | 0 | 0 | 29 | 58 |
| The same with libwebp | 0 | 0 | 0 | 29 | 58 |

For all lossy files, both decoders show the same number of rows. For the lossless files, this decoder shows 7 to 23% of the rows when a tenth of the file is there, where libwebp shows none. From a quarter of the file on, it shows the same number or up to three percentage points more.

## Memory

The peak growth of the heap per pixel for the three largest images, without the file:

| | At once | In steps, with one returned image |
|---|---:|---:|
| Lossless | 4.0–4.5 bytes | 12.0–13.0 bytes |
| Lossy | 4.0–4.1 bytes | 8.0–8.5 bytes |

## Decoding at once

The changes to the shared decoders do not slow down decoding at once. Against `main`, in alternating runs on the same seven files without `bryce`, the time changes by +0.15% for lossless and −0.28% for lossy files, which is within the noise.

## Binary size

The program that decodes one image at once, described in [M3](m3-vp8-decoder.md), grows even though it does not use the new type, because Swift keeps public types in the binary. On macOS, the code grows by 30 KB and the stripped program by 51 KB, to 300 KB. The linker rounds segments up to 16 KB.
