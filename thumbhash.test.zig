const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const Smith = testing.Smith;

const thumbhash = @import("thumbhash");

// Expected values from evanw's Rust crate (thumbhash 0.1.0, f32).
// Inputs are integer-only so Zig rebuilds them bit-for-bit; together they cover every hash length (17..25).

const Pattern = union(enum) {
    solid: [4]u8,
    odd, // [x*80, y*36, 128, 255]
    checker, // 4px squares: white / [20, 20, 120, 255]
    alpha_checker, // [x*4, y*4, 128], alpha 255/0 in 8px squares
    noise: struct { seed: u32, alpha: bool }, // xorshift32, little-endian bytes per pixel
};

const Fixture = struct {
    name: []const u8,
    w: u32,
    h: u32,
    pattern: Pattern,
    hash: []const u8, // hex
    average_bits: [4]u32,
    aspect_bits: u32,
    decoded_w: u32,
    decoded_h: u32,
    decoded_crc: u32, // std.hash.Crc32 of the decoded RGBA
};

const fixtures = [_]Fixture{
    .{ .name = "solid_red_1x1", .w = 1, .h = 1, .pattern = .{ .solid = .{ 255, 0, 0, 255 } }, .hash = "d5fb2b077f07f807878887808f8088f80787707008078700", .average_bits = .{ 0x3f7f52a0, 0x00000000, 0x3bad6000, 0x3f800000 }, .aspect_bits = 0x3f800000, .decoded_w = 32, .decoded_h = 32, .decoded_crc = 0x8d813e87 },
    .{ .name = "transparent_10x10", .w = 10, .h = 10, .pattern = .{ .solid = .{ 0, 0, 0, 0 } }, .hash = "00088205000000000000000000000000000000000000000000", .average_bits = .{ 0x3c58b86b, 0x00000000, 0x00000000, 0x00000000 }, .aspect_bits = 0x3f800000, .decoded_w = 32, .decoded_h = 32, .decoded_crc = 0x8df22147 },
    .{ .name = "odd_3x7", .w = 3, .h = 7, .pattern = .odd, .hash = "dac609331a71808888878787818018f878", .average_bits = .{ 0x3e9e79e9, 0x3ed75d77, 0x3f020820, 0x3f800000 }, .aspect_bits = 0x3edb6db7, .decoded_w = 14, .decoded_h = 32, .decoded_crc = 0xdb3a1881 },
    .{ .name = "noise_50x100", .w = 50, .h = 100, .pattern = .{ .noise = .{ .seed = 0x2545f491, .alpha = false } }, .hash = "20080204007a52784aa599f7576cf84b46e0fc", .average_bits = .{ 0x3f056b03, 0x3f015ac1, 0x3efea53f, 0x3f800000 }, .aspect_bits = 0x3f124925, .decoded_w = 18, .decoded_h = 32, .decoded_crc = 0x757dfbb8 },
    .{ .name = "noise_57x83", .w = 57, .h = 83, .pattern = .{ .noise = .{ .seed = 0x9e3779b9, .alpha = false } }, .hash = "20f8010500b5e76e763478663b75b8f4754f7bbfa7", .average_bits = .{ 0x3f015ac2, 0x3f056b03, 0x3efea53f, 0x3f800000 }, .aspect_bits = 0x3f36db6e, .decoded_w = 23, .decoded_h = 32, .decoded_crc = 0x612b5d1e },
    .{ .name = "alpha_noise_100x67", .w = 100, .h = 67, .pattern = .{ .noise = .{ .seed = 0xdeadbeef, .alpha = true } }, .hash = "e007820380079937ab68804f486780f25f6e9675798b99", .average_bits = .{ 0x3f02b582, 0x3efd4a80, 0x3f04bda2, 0x3eeeeeef }, .aspect_bits = 0x3fd55555, .decoded_w = 32, .decoded_h = 19, .decoded_crc = 0x30a86c0d },
    .{ .name = "checker_32x32", .w = 32, .h = 32, .pattern = .checker, .hash = "6606020700878877c7d8f78788787d8e87f787777f000000", .average_bits = .{ 0x3f0ad603, 0x3f06c5c1, 0x3f3da130, 0x3f800000 }, .aspect_bits = 0x3f800000, .decoded_w = 32, .decoded_h = 32, .decoded_crc = 0x7a102c28 },
    .{ .name = "alpha_checker_64x64", .w = 64, .h = 64, .pattern = .alpha_checker, .hash = "df07861d0c0880868087786888808008f8888788e8f878778f", .average_bits = .{ 0x3efd4a80, 0x3ef529fc, 0x3f00ad60, 0x3f088889 }, .aspect_bits = 0x3f800000, .decoded_w = 32, .decoded_h = 32, .decoded_crc = 0x5acaf5d8 },
};

fn fixtureRGBA(gpa: Allocator, f: Fixture) ![]u8 {
    const rgba = try gpa.alloc(u8, f.w * f.h * 4);
    var state: u32 = switch (f.pattern) {
        .noise => |n| n.seed,
        else => 0,
    };
    var i: usize = 0;
    for (0..f.h) |y| for (0..f.w) |x| {
        const px: [4]u8 = switch (f.pattern) {
            .solid => |c| c,
            .odd => .{ @intCast(x * 80), @intCast(y * 36), 128, 255 },
            .checker => if ((x / 4 + y / 4) % 2 == 0) .{ 255, 255, 255, 255 } else .{ 20, 20, 120, 255 },
            .alpha_checker => .{ @intCast(x * 4), @intCast(y * 4), 128, if ((x / 8 + y / 8) % 2 == 0) 255 else 0 },
            .noise => |n| blk: {
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                const b: [4]u8 = @bitCast(std.mem.nativeToLittle(u32, state));
                break :blk .{ b[0], b[1], b[2], if (n.alpha) b[3] else 255 };
            },
        };
        @memcpy(rgba[i..][0..4], &px);
        i += 4;
    };
    return rgba;
}

fn expectedHash(f: Fixture) !thumbhash.Hash {
    var hash: thumbhash.Hash = .{ .buf = undefined, .len = @intCast(f.hash.len / 2) };
    _ = try std.fmt.hexToBytes(hash.buf[0..hash.len], f.hash);
    return hash;
}

test "encodeRGBA matches the Rust reference" {
    const gpa = testing.allocator;
    for (fixtures) |f| {
        const rgba = try fixtureRGBA(gpa, f);
        defer gpa.free(rgba);
        const expected = try expectedHash(f);

        const hash = try thumbhash.encodeRGBA(gpa, f.w, f.h, rgba);
        testing.expectEqualSlices(u8, expected.buf[0..expected.len], hash.buf[0..hash.len]) catch |err| {
            std.debug.print("fixture {s}\n", .{f.name});
            return err;
        };
    }
}

test "decodeRGBA matches the Rust reference" {
    const gpa = testing.allocator;
    for (fixtures) |f| {
        const hash = try expectedHash(f);
        var image = try thumbhash.decodeRGBA(gpa, hash.buf[0..hash.len]);
        defer image.deinit(gpa);

        try testing.expectEqual(f.decoded_w, image.width);
        try testing.expectEqual(f.decoded_h, image.height);
        // Exact match; on a mismatch, suspect cos rounding before the algorithm.
        testing.expectEqual(f.decoded_crc, std.hash.Crc32.hash(image.rgba)) catch |err| {
            std.debug.print("fixture {s}\n", .{f.name});
            return err;
        };
    }
}

test "averageRGBA and aspectRatio match the Rust reference" {
    for (fixtures) |f| {
        const hash = try expectedHash(f);
        const avg = try thumbhash.averageRGBA(hash.buf[0..hash.len]);
        for (avg, f.average_bits) |got, want| try testing.expectEqual(want, @as(u32, @bitCast(got)));
        try testing.expectEqual(f.aspect_bits, @as(u32, @bitCast(try thumbhash.aspectRatio(hash.buf[0..hash.len]))));
    }
}

test "truncated hashes are rejected" {
    // Rust's decoder errs on every prefix; its averageRGBA only checks for 5 bytes (and panics on
    // a 5-byte alpha hash). This rejects any length the header doesn't imply.
    const gpa = testing.allocator;
    for (fixtures) |f| {
        const hash = try expectedHash(f);
        for (0..hash.len) |len| {
            const short = hash.buf[0..len];
            try testing.expectError(thumbhash.Error.BadHash, thumbhash.decodeRGBA(gpa, short));
            try testing.expectError(thumbhash.Error.BadHash, thumbhash.averageRGBA(short));
        }
    }
}

test "a hash with no luma short side is rejected" {
    // Its aspect ratio would be 0 or infinite
    const bytes: [17]u8 = @splat(0);
    try testing.expectError(thumbhash.Error.BadHash, thumbhash.Hash.fromSlice(&bytes));
}

test "bad images are rejected" {
    const gpa = testing.allocator;
    const rgba: [101 * 4]u8 = @splat(0);
    try testing.expectError(thumbhash.Error.BadInput, thumbhash.encodeRGBA(gpa, 0, 0, &.{}));
    try testing.expectError(thumbhash.Error.BadInput, thumbhash.encodeRGBA(gpa, 1, 0, &.{}));
    try testing.expectError(thumbhash.Error.BadInput, thumbhash.encodeRGBA(gpa, 2, 2, rgba[0..15]));
    try testing.expectError(thumbhash.Error.ImageTooLarge, thumbhash.encodeRGBA(gpa, 101, 1, &rgba));
    try testing.expectError(thumbhash.Error.ImageTooLarge, thumbhash.encodeRGBA(gpa, 1, 101, &rgba));
}

test "base64 round trips, with or without padding" {
    for (fixtures) |f| {
        const hash = try expectedHash(f);
        var buf: [thumbhash.max_base64_len]u8 = undefined;
        const text = hash.toBase64(&buf);

        for ([_][]const u8{ text, std.mem.trimEnd(u8, text, "=") }) |input| {
            const decoded = try thumbhash.Hash.fromBase64(input);
            try testing.expectEqualSlices(u8, hash.slice(), decoded.slice());
        }
    }
    for ([_][]const u8{ "", "!!!!", "AAAA", &@as([100]u8, @splat('A')) }) |bad| {
        try testing.expectError(thumbhash.Error.BadHash, thumbhash.Hash.fromBase64(bad));
    }
}

test "toDataUrl" {
    const gpa = testing.allocator;
    const hash = try expectedHash(fixtures[2]);
    const url = try hash.toDataUrl(gpa);
    defer gpa.free(url);

    try testing.expectStringStartsWith(url, "data:image/png;base64,");
    // Checked once by opening it with another PNG decoder and comparing with decoded_crc
    try testing.expectEqual(0xb7fec96d, std.hash.Crc32.hash(url));
}

fn hashToEverything(gpa: Allocator, hash: thumbhash.Hash) !void {
    var image = try thumbhash.decodeRGBAHash(gpa, hash);
    defer image.deinit(gpa);
    const url = try image.toDataUrl(gpa);
    defer gpa.free(url);
}

test "nothing leaks when an allocation fails" {
    const hash = try expectedHash(fixtures[0]);
    try testing.checkAllAllocationFailures(testing.allocator, hashToEverything, .{hash});
}

// Fuzzing. `zig build test` runs each of these once. To keep going: zig build test --fuzz -Doptimize=ReleaseSafe

test "fuzz hashes" {
    try testing.fuzz({}, fuzzHash, .{});
}

/// Hashes can come from anywhere, so any bytes have to either be rejected or decode safely.
fn fuzzHash(_: void, smith: *Smith) !void {
    const gpa = testing.allocator;
    var buf: [thumbhash.max_hash_len + 5]u8 = undefined;
    const bytes = buf[0..smith.slice(&buf)];
    const hash = thumbhash.Hash.fromSlice(bytes) catch |err| return testing.expectEqual(thumbhash.Error.BadHash, err);

    try hashToEverything(gpa, hash);
    for (thumbhash.averageRGBAHash(hash)) |channel| try testing.expect(channel >= 0 and channel <= 1);
    const ratio = thumbhash.aspectRatioHash(hash);
    try testing.expect(ratio >= 1.0 / 7.0 and ratio <= 7);
}

test "fuzz images" {
    try testing.fuzz({}, fuzzImage, .{});
}

/// Every valid image has to give a hash that we accept ourselves.
fn fuzzImage(_: void, smith: *Smith) !void {
    const gpa = testing.allocator;
    const width = smith.valueRangeAtMost(u32, 1, 100);
    const height = smith.valueRangeAtMost(u32, 1, 100);

    // A few pixels repeated, since fuzzing all 10,000 would be slow
    var tile: [16][4]u8 = undefined;
    smith.bytes(@ptrCast(&tile));
    const tile_len = smith.valueRangeAtMost(u32, 1, tile.len);

    const pixels = try gpa.alloc([4]u8, width * height);
    defer gpa.free(pixels);
    for (pixels, 0..) |*pixel, i| pixel.* = tile[i % tile_len];

    const hash = try thumbhash.encodeRGBA(gpa, width, height, @ptrCast(pixels));
    _ = try thumbhash.Hash.fromSlice(hash.slice());
    try hashToEverything(gpa, hash);
}
