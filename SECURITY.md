# Security Policy

swift-raster-webp processes untrusted files, so memory-safety and denial-of-service problems count as security issues.

## Reporting a vulnerability

Please report vulnerabilities privately through [GitHub Security Advisories](https://github.com/BZsombor/swift-raster-webp/security/advisories/new). Do not open a public issue.

Include the affected version, the platform, and a file or steps that reproduce the problem.

## No warranty

This is a free open source project, provided as is. There is no warranty, no support, no response time, and no commitment to fix a reported problem or to publish further releases. Sections 7 and 8 of the [license](LICENSE) apply. Check for yourself whether the package suits your purpose.

## Decoding untrusted files

The decoder is designed to report an error for a damaged or hostile file. The defaults of `WebPDecodingLimits` suit applications that open files of their users, and accept images that need up to 2 GB. A server should set limits that match the images it expects:

```swift
let limits = WebPDecodingLimits(
    maximumPixelCount: 16_000_000,
    maximumMemoryByteCount: 256 << 20,
    maximumFrameCount: 1_000,
    maximumAnimationPixelCount: 500_000_000
)
let image = try WebPDecoder.decode(bytes, options: WebPDecodingOptions(limits: limits))
```

[docs/security-audit.md](docs/security-audit.md) describes what was checked and how.
