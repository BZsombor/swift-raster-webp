# Decoding animations

Play an animation, repeat it, and reuse memory for its frames.

## Overview

``WebPAnimationDecoder`` decodes one frame at a time and returns the whole canvas with it, ready to show. The blending and disposal of the frames are already applied. A still image decodes as an animation of one frame, so the same code can show both.

## Play an animation

Every frame has the time at which it starts. Waiting for that time, instead of sleeping for the duration of each frame, keeps the time that decoding takes from adding up:

```swift
var decoder = try WebPAnimationDecoder(bytes)
let clock = ContinuousClock()
let start = clock.now

while let frame = try decoder.nextFrame() {
    try await clock.sleep(until: start + frame.timestamp)
    show(frame.image)
}
```

The last frame stays visible for its `duration`.

Durations are reported as the file stores them, and a file can store 0. A player should apply a minimum of its own, because an animation of such frames would otherwise run without a pause.

## Decode Foundation data

The decoder keeps the file while it decodes the frames, so it takes an array instead of a `Span`. Copy the bytes of a `Data` value into one:

```swift
let data = try Data(contentsOf: url)
var decoder = try WebPAnimationDecoder([UInt8](data))
```

## Repeat an animation

The file says how many times the animation plays, where 0 means forever. ``WebPAnimationDecoder/reset()`` returns to the first frame:

```swift
let loopCount = decoder.info.animation?.loopCount ?? 1
var finishedLoops = 0

while loopCount == 0 || finishedLoops < loopCount {
    try Task.checkCancellation()
    while let frame = try decoder.nextFrame() {
        show(frame.image, for: frame.duration)
    }
    decoder.reset()
    finishedLoops += 1
}
```

Every play decodes the frames again. For a short animation that repeats often, keeping the decoded frames can be the better choice, at four bytes per pixel of the canvas for each frame.

## Reuse the memory of the frames

``WebPAnimationDecoder/nextFrame()`` allocates a new image for each frame. ``WebPAnimationDecoder/nextFrame(into:bytesPerRow:)`` writes into memory that the caller provides:

```swift
let bytesPerRow = decoder.info.width * 4
var pixels = Data(count: bytesPerRow * decoder.info.height)

while true {
    var output = pixels.mutableSpan
    guard let timing = try decoder.nextFrame(into: &output, bytesPerRow: bytesPerRow) else {
        break
    }
    show(pixels, for: timing.duration)
}
```

Creating the decoder has already checked the canvas against the pixel and memory limits, so this allocation stays within them.

The decoder itself keeps one canvas between calls, and a buffer for frames that it cannot decode straight onto the canvas.

## Inspect the frames

``WebPAnimationDecoder/frames`` returns the position, size, timing, blending and disposal of every frame without decoding pixels:

```swift
let totalDuration = decoder.frames.reduce(Duration.zero) { $0 + $1.duration }
```

## Know how frames are combined

- The canvas starts transparent. The background color of the file, which the format describes as a hint, is only reported in `WebPAnimationInfo`.
- Frames are blended in the color values that the file stores, not in linear light.
- After an error in a frame, every call throws the same error until ``WebPAnimationDecoder/reset()``. The frames returned before the error stay valid.
