const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const max_hash_len = 25;
pub const max_base64_len = std.base64.standard.Encoder.calcSize(max_hash_len);

pub const Error = error{ ImageTooLarge, BadInput, BadHash, OutOfMemory };
pub const Image = struct {
    w: u32,
    h: u32,
    rgba: []u8,

    pub fn deinit(self: *Image, gpa: Allocator) void {
        gpa.free(self.rgba);
        self.* = undefined;
    }
};

pub const Hash = struct {
    buf: [max_hash_len]u8,
    len: u8,
};

/// Encodes an RGBA image to a ThumbHash. RGB should not be premultiplied by A.
///
/// * `w`: The width of the input image. Must be ≤100px.
/// * `h`: The height of the input image. Must be ≤100px.
/// * `rgba`: The pixels in the input image, row-by-row. Must have `w*h*4` elements.
pub fn encodeRGBA(scratch: Allocator, w: u32, h: u32, rgba: []const u8) Error!Hash {
    _ = scratch; // autofix
    _ = w; // autofix
    _ = h; // autofix
    _ = rgba; // autofix
}

/// Decodes a ThumbHash to an RGBA image.
///
/// RGB is not be premultiplied by A. Returns the width, height, and pixels of
/// the rendered placeholder image. An error will be returned if the input is
/// too short.
pub fn decodeRGBA(gpa: Allocator, hash: []const u8) Error!Image {
    _ = gpa; // autofix
    _ = hash; // autofix
}

/// Extracts the average color from a ThumbHash.
///
/// Returns the RGBA values where each value ranges from 0 to 1. RGB is not be
/// premultiplied by A. An error will be returned if the input is too short.
pub fn averageRGBA(hash: []const u8) Error![4]f32 {
    _ = hash; // autofix
}

/// Extracts the approximate aspect ratio of the original image.
///
/// An error will be returned if the input is too short.
pub fn aspectRatio(hash: []const u8) Error!f32 {
    _ = hash; // autofix
}
