const std = @import("std");
const thumbhash = @import("thumbhash");
const zstbi = @import("zstbi");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();

    try zstbi.init(allocator);
    defer zstbi.deinit();

    var image = try zstbi.Image.loadFromFile("flower.jpg", 4);
    defer image.deinit();

    const hash = try thumbhash.encodeRGBA(allocator, image.width, image.height, image.data);

    var base64_buf: [thumbhash.max_base64_len]u8 = undefined;
    const base64_hash = hash.toBase64(&base64_buf);

    std.debug.print("{x}\n{s}\n", .{ hash.slice(), base64_hash });

    //

    const d_hash = try thumbhash.Hash.fromBase64(base64_hash);
    var decoded = try thumbhash.decodeRGBAHash(allocator, d_hash);
    defer decoded.deinit(allocator);

    const placeholder: zstbi.Image = .{
        .data = decoded.rgba,
        .width = decoded.width,
        .height = decoded.height,
        .num_components = 4,
        .bytes_per_component = 1,
        .bytes_per_row = decoded.width * 4,
        .is_hdr = false,
    };
    try placeholder.writeToFile("output.png", .png);
}
