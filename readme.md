# thumbhash

Zig port of [ThumbHash](https://github.com/evanw/thumbhash), a very compact representation of an image placeholder.
A hash is 17 to 25 bytes, and keeps the average color, the aspect ratio, and transparency.

## Zig Version

0.17.1

## Example

(check the example dir for a working example that loads a jpg)

```zig
const thumbhash = @import("thumbhash");

// width and height have to be 100 or less
const hash = try thumbhash.encodeRGBA(gpa, width, height, rgba);

var buf: [thumbhash.max_base64_len]u8 = undefined;
const text = hash.toBase64(&buf);

const same_hash = try thumbhash.Hash.fromBase64(text);
var image = try thumbhash.decodeRGBAHash(gpa, same_hash);
defer image.deinit(gpa);

const png = try image.toPng(gpa);
defer gpa.free(png);

// or go straight to something you can put in an <img src>
const url = try same_hash.toDataUrl(gpa, arena);
defer gpa.free(url);
```

## Usage

Add it to your project using

```sh
zig fetch --save git+https://github.com/zivoy/thumbhash
```

Then in your `build.zig` file

```zig
const thumbhash = b.dependency("thumbhash", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("thumbhash", thumbhash.module("root"));
```

## Functions

| Function                           | Description                                     |
| ---------------------------------- | ----------------------------------------------- |
| `encodeRGBA`                       | RGBA pixels to a `Hash`                         |
| `decodeRGBA`                       | hash to an `Image`, up to 32x32                 |
| `averageRGBA`                      | average color of a hash, each channel is 0 to 1 |
| `aspectRatio`                      | approximate aspect ratio of the original image  |
| `Hash.slice`, `Hash.fromSlice`     | to and from raw bytes                           |
| `Hash.toBase64`, `Hash.fromBase64` | to and from base64                              |
| `Hash.toDataUrl`                   | hash to a PNG data URL                          |
| `Image.toPng`, `Image.toDataUrl`   | decoded image to a PNG or a PNG data URL        |

`decodeRGBA`, `averageRGBA` and `aspectRatio` take bytes, and have a version ending in `Hash` that takes a `Hash`.

## Notes

- RGBA is 4 bytes per pixel, row by row, and not premultiplied by alpha
- Images over 100x100 need to be resized before encoding
- The output was tested against the Rust implementation
- PNGs are not compressed

## Benchmarks

`zig build bench` on a 12th Gen Intel Core i5-1240P with Zig 0.17.1, median time per call in µs

| Image                 | Mode          | Encode | Decode | Data URL |
| --------------------- | ------------- | -----: | -----: | -------: |
| square 100x100        | `ReleaseSafe` |  292.9 |   62.0 |     72.3 |
|                       | `ReleaseFast` |  244.3 |   26.2 |     35.5 |
| square, alpha 100x100 | `ReleaseSafe` |  291.6 |   68.8 |     79.4 |
|                       | `ReleaseFast` |  251.3 |   30.6 |     41.1 |
| book cover 67x100     | `ReleaseSafe` |  173.1 |   41.4 |     48.9 |
|                       | `ReleaseFast` |  143.5 |   17.0 |     24.0 |
| small 32x32           | `ReleaseSafe` |   32.8 |   63.3 |     73.1 |
|                       | `ReleaseFast` |   26.1 |   26.4 |     35.9 |

Data URL includes the decode

## Development

```sh
zig build test
zig build bench
zig build test --fuzz=100K --release=safe # fuzzing doesn't work in debug builds
```

# Contributing

Just make a pr

# Acknowledgments

This project is a port of [ThumbHash](https://github.com/evanw/thumbhash) by [Evan Wallace](https://github.com/evanw), licensed under the [MIT License](https://github.com/evanw/thumbhash/blob/main/LICENSE.md).

# License

This project is licensed under the [MIT License](./license.txt).
