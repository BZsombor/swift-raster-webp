# Example

`webp-info` prints the properties of WebP files: size, compression, transparency, metadata and the frames of an animation. With `--decode` it also decodes every frame.

```bash
swift run -c release --package-path Examples webp-info --decode Tests/DocumentationTests/Fixtures/animation.webp
```

It shows how to read a file with Foundation, report errors, set limits for untrusted files and decode an animation with the `RasterWebPDecoder` product.

The exit code is 0 if every file could be read, 1 if one could not, and 2 for wrong arguments.
