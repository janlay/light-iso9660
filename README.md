# light-iso9660

`light-iso9660` is a lightweight, read-only ISO9660 parser for Swift.

Current version: `0.1.0`

## License

Apache-2.0. See [LICENSE](./LICENSE). Distributions should include [NOTICE](./NOTICE).

## What it can do

- Open an `.iso` image from a `URL` or a custom byte source
- Read the primary volume descriptor
- Enumerate directories
- Resolve paths case-insensitively for standard ISO9660 names
- Read file contents
- Stream file contents in chunks

## What it does not do

- Write or modify images
- Mount images
- Support UDF
- Support image repair or reconstruction
- Provide a general archive abstraction

## Requirements

- Swift 5.9 or later
- macOS 13 or later for the current package configuration

## Build

```bash
make build
```

The build output is written to a temporary scratch directory:

```bash
/tmp/light-iso9660-build
```

## Test

```bash
make test
```

## Clean

```bash
make clean
```

## Usage

```swift
import Foundation
import LightISO9660

let fs = try ISOFileSystem(url: URL(fileURLWithPath: "/path/to/image.iso"))
let root = try fs.children(of: "/")
let data = try fs.contentsOfFile(at: "/README.TXT")
```

You can also provide a custom media implementation by conforming to `ISOImageMedia`.

## Current scope

The first version focuses on the simplest read path:

- Primary volume descriptor parsing
- Directory record parsing
- File extent reading
- Basic error reporting

Joliet, Rock Ridge, SUSP, El Torito, and multi-extent files are not part of the initial scope.
