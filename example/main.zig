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

    //

    var decoded = try thumbhash.decodeRGBAHash(allocator, hash);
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

    const base64_buf = try allocator.alloc(u8, thumbhash.max_base64_len);
    defer allocator.free(base64_buf);
    const base64 = std.base64.standard.Encoder.encode(base64_buf, hash.slice());

    std.debug.print("{x}\n{s}\n", .{ hash.slice(), base64 });
}
