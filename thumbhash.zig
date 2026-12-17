const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const options = @import("options");

pub const max_hash_len = 25;
pub const max_base64_len = std.base64.standard.Encoder.calcSize(max_hash_len);

pub const Error = error{ ImageTooLarge, BadInput, BadHash, OutOfMemory };
pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,

    pub fn deinit(self: *Image, gpa: Allocator) void {
        gpa.free(self.rgba);
        self.* = undefined;
    }

    pub fn toPng(self: *const Image, gpa: Allocator) Error![]const u8 {
        return rgbaToPng(gpa, self.width, self.height, self.rgba);
    }

    /// PNG data URL, for an `<img src>`
    pub fn toDataUrl(self: *const Image, gpa: Allocator, scratch: Allocator) Error![]const u8 {
        const png = try self.toPng(scratch);
        defer scratch.free(png);

        const prefix = "data:image/png;base64,";
        const encoder = std.base64.standard.Encoder;
        const url = try gpa.alloc(u8, prefix.len + encoder.calcSize(png.len));
        @memcpy(url[0..prefix.len], prefix);
        _ = encoder.encode(url[prefix.len..], png);
        return url;
    }
};

pub const Hash = struct {
    buf: [max_hash_len]u8,
    len: u8, // 17..max_hash_len

    pub const Header = packed struct(u40) {
        /// l_dc
        luma_average: u6,
        /// p_dc
        chroma_yb_average: u6,
        /// q_dc
        chroma_rg_average: u6,
        /// l_scale
        luma_ac_scale: u5,
        has_alpha: bool,

        /// l_count
        luma_short_side: u3,
        /// p_scale
        chroma_yb_ac_scale: u6,
        /// q_scale
        chroma_rg_ac_scale: u6,
        /// is_landscape
        orientation: enum(u1) { portrait, landscape },
    };

    pub const Alpha = packed struct(u8) {
        average: u4,
        ac_scale: u4,
    };

    pub const Prefix = packed union {
        without_alpha: packed struct(u48) { header: Header, ac_first: u8 },
        with_alpha: packed struct(u48) { header: Header, alpha: Alpha },
    };

    pub fn slice(self: *const Hash) []const u8 {
        return self.buf[0..self.len];
    }
    pub fn header(self: *const Hash) Header {
        return @bitCast(std.mem.readInt(u40, self.buf[0..5], .little));
    }
    pub fn prefix(self: *const Hash) Prefix {
        return @bitCast(std.mem.readInt(u48, self.buf[0..6], .little));
    }
    pub fn alpha(self: *const Hash) ?Alpha {
        const p = self.prefix();
        if (p.with_alpha.header.has_alpha) return p.with_alpha.alpha;
        return null;
    }

    pub fn toBase64(self: *const Hash, out: *[max_base64_len]u8) []const u8 {
        return std.base64.standard.Encoder.encode(out, self.slice());
    }

    pub fn fromBase64(text: []const u8) Error!Hash {
        const decoder = std.base64.standard_no_pad.Decoder;
        const unpadded = std.mem.trimEnd(u8, text, "=");
        const len = decoder.calcSizeForSlice(unpadded) catch return Error.BadHash;
        if (len > max_hash_len) return Error.BadHash;

        var bytes: [max_hash_len]u8 = undefined;
        decoder.decode(bytes[0..len], unpadded) catch return Error.BadHash;
        return fromSlice(bytes[0..len]);
    }

    /// Decodes to a PNG data URL, for an `<img src>`
    pub fn toDataUrl(self: *const Hash, gpa: Allocator, scratch: Allocator) Error![]const u8 {
        var image = try self.decodeRGBA(scratch);
        defer image.deinit(scratch);
        return image.toDataUrl(gpa, scratch);
    }

    /// Luma frequencies in x and y, before the minimum of 3. Their ratio is the aspect ratio.
    fn lumaSize(self: *const Hash) [2]u32 {
        const head = self.header();
        const long_side: u32 = if (head.has_alpha) 5 else 7;
        return switch (head.orientation) {
            .landscape => .{ long_side, head.luma_short_side },
            .portrait => .{ head.luma_short_side, long_side },
        };
    }
    pub fn acCount(self: *const Hash) u32 {
        const num_x, const num_y = self.lumaSize();
        const alpha_count = if (self.header().has_alpha) acCoefficientCount(5, 5) else 0;
        return acCoefficientCount(@max(3, num_x), @max(3, num_y)) + 2 * acCoefficientCount(3, 3) + alpha_count;
    }

    pub fn fromSlice(bytes: []const u8) Error!Hash {
        if (bytes.len < 6 or bytes.len > max_hash_len) return Error.BadHash;
        var hash: Hash = .{ .buf = @splat(0), .len = @intCast(bytes.len) };
        @memcpy(hash.buf[0..bytes.len], bytes);

        const head = hash.header();
        if (head.luma_short_side == 0) return Error.BadHash;
        const ac_start: u32 = if (head.has_alpha) 6 else 5;
        if (bytes.len != ac_start + (hash.acCount() + 1) / 2) return Error.BadHash;
        return hash;
    }

    /// AC nibbles in order (L, then P, Q, A), low nibble first
    pub const AcNibbleReader = struct {
        bytes: []const u8,
        count: u32 = 0,

        pub fn next(self: *AcNibbleReader) u4 {
            const byte = self.bytes[self.count / 2];
            defer self.count += 1;
            return @truncate(if (self.count % 2 == 0) byte else byte >> 4);
        }
    };

    pub const AcNibbleWriter = struct {
        bytes: []u8,
        count: u32 = 0,

        fn push(self: *AcNibbleWriter, value: u4) void {
            const shift: u3 = if (self.count % 2 == 0) 0 else 4;
            self.bytes[self.count / 2] |= @as(u8, value) << shift;
            self.count += 1;
        }

        fn byteLen(self: AcNibbleWriter) u32 {
            return (self.count + 1) / 2;
        }
    };

    pub fn ac(self: *const Hash) AcNibbleReader {
        const start: u32 = if (self.header().has_alpha) 6 else 5;
        return .{ .bytes = self.buf[start..self.len] };
    }

    pub fn decodeRGBA(self: *const Hash, gpa: Allocator) error{OutOfMemory}!Image {
        return decodeRGBAHash(gpa, self);
    }
    pub fn averageRGBA(self: *const Hash) [4]f32 {
        return averageRGBAHash(self);
    }
    pub fn aspectRatio(self: *const Hash) f32 {
        return aspectRatioHash(self);
    }
};

fn acCoefficientCount(num_x: u32, num_y: u32) u32 {
    var kept: u32 = 0;
    for (0..num_y) |cy| {
        const rows_from_bottom = num_y - @as(u32, @intCast(cy));
        kept += std.math.divCeil(u32, num_x * rows_from_bottom, num_y) catch unreachable;
    }
    const dc_term = 1;
    return kept - dc_term;
}

/// Encodes an RGBA image to a ThumbHash. RGB should not be premultiplied by A.
///
/// * `width`: The width of the input image. Must be ≤100px.
/// * `height`: The height of the input image. Must be ≤100px.
/// * `rgba`: The pixels in the input image, row-by-row. Must have `w*h*4` elements.
pub fn encodeRGBA(scratch: Allocator, width: u32, height: u32, rgba: []const u8) Error!Hash {
    if (width > 100 or height > 100) return Error.ImageTooLarge;
    if (width == 0 or height == 0) return Error.BadInput;
    if (width * height * 4 != rgba.len) return Error.BadInput;

    const n_pixels = width * height;
    assert(rgba.len / 4 == n_pixels);

    var avg_r: f32 = 0;
    var avg_g: f32 = 0;
    var avg_b: f32 = 0;
    var avg_a: f32 = 0;
    for (0..n_pixels) |i| {
        const idx = i * 4;
        const alpha = @as(f32, @floatFromInt(rgba[idx + 3])) / 255;

        avg_r += alpha / 255 * @as(f32, @floatFromInt(rgba[idx + 0]));
        avg_g += alpha / 255 * @as(f32, @floatFromInt(rgba[idx + 1]));
        avg_b += alpha / 255 * @as(f32, @floatFromInt(rgba[idx + 2]));
        avg_a += alpha;
    }
    if (avg_a > 0) {
        avg_r /= avg_a;
        avg_g /= avg_a;
        avg_b /= avg_a;
    }

    const has_alpha: bool = avg_a < @as(f32, @floatFromInt(width * height));
    const luma_long_side: u32 = if (has_alpha) 5 else 7;

    const long_side: f32 = @floatFromInt(@max(width, height));
    const luma_num_x: u32 = @round(@max(@as(f32, @floatFromInt(luma_long_side * width)) / long_side, 1));
    const luma_num_y: u32 = @round(@max(@as(f32, @floatFromInt(luma_long_side * height)) / long_side, 1));

    const storage = try scratch.alloc(f32, 4 * n_pixels);
    defer scratch.free(storage);

    var channel_luma = storage[0..n_pixels];
    var channel_chroma_yb = storage[n_pixels..][0..n_pixels];
    var channel_chroma_rg = storage[2 * n_pixels ..][0..n_pixels];
    var channel_alpha = storage[3 * n_pixels ..][0..n_pixels];

    // Convert the image from RGBA to LPQA (composite atop the average color)
    for (0..n_pixels) |i| {
        const idx = i * 4;
        const alpha = @as(f32, @floatFromInt(rgba[idx + 3])) / 255;
        const r = avg_r * (1 - alpha) + alpha / 255 * @as(f32, @floatFromInt(rgba[idx + 0]));
        const g = avg_g * (1 - alpha) + alpha / 255 * @as(f32, @floatFromInt(rgba[idx + 1]));
        const b = avg_b * (1 - alpha) + alpha / 255 * @as(f32, @floatFromInt(rgba[idx + 2]));

        channel_luma[i] = (r + g + b) / 3;
        channel_chroma_yb[i] = (r + g) / 2 - b;
        channel_chroma_rg[i] = (r - g);
        channel_alpha[i] = alpha;
    }

    // Encode using the DCT into DC (constant) and normalized AC (varying) terms
    const cos_x = cosineTable(max_side, width);
    const cos_y = cosineTable(max_side, height);
    const encoded_luma = encodeChannel(channel_luma, width, height, @max(3, luma_num_x), @max(3, luma_num_y), &cos_x, &cos_y);
    const encoded_chroma_yb = encodeChannel(channel_chroma_yb, width, height, 3, 3, &cos_x, &cos_y);
    const encoded_chroma_rg = encodeChannel(channel_chroma_rg, width, height, 3, 3, &cos_x, &cos_y);
    const encoded_alpha = if (has_alpha) encodeChannel(channel_alpha, width, height, 5, 5, &cos_x, &cos_y) else null;

    const is_landscape = width > height;
    const header: Hash.Header = .{
        .luma_average = quantizer_luma_average.write(encoded_luma.average),
        .chroma_yb_average = quantizer_chroma_average.write(encoded_chroma_yb.average),
        .chroma_rg_average = quantizer_chroma_average.write(encoded_chroma_rg.average),
        .luma_ac_scale = quantizer_luma_ac_scale.write(encoded_luma.ac_scale),
        .has_alpha = has_alpha,

        .luma_short_side = @intCast(if (is_landscape) luma_num_y else luma_num_x),
        .chroma_yb_ac_scale = quantizer_chroma_ac_scale.write(encoded_chroma_yb.ac_scale),
        .chroma_rg_ac_scale = quantizer_chroma_ac_scale.write(encoded_chroma_rg.ac_scale),
        .orientation = if (is_landscape) .landscape else .portrait,
    };

    var hash: Hash = .{ .buf = @splat(0), .len = 5 };
    std.mem.writeInt(u40, hash.buf[0..5], @bitCast(header), .little);

    if (encoded_alpha) |channel| {
        const alpha_byte: Hash.Alpha = .{
            .average = quantizer_alpha.write(channel.average),
            .ac_scale = quantizer_alpha.write(channel.ac_scale),
        };
        hash.buf[5] = @bitCast(alpha_byte);
        hash.len = 6;
    }

    var writer: Hash.AcNibbleWriter = .{ .bytes = hash.buf[hash.len..] };
    for ([_]*const EncodedChannel{ &encoded_luma, &encoded_chroma_yb, &encoded_chroma_rg }) |channel| {
        for (channel.ac[0..channel.ac_len]) |value| writer.push(quantizer_ac.write(value));
    }
    if (encoded_alpha) |channel| {
        for (channel.ac[0..channel.ac_len]) |value| writer.push(quantizer_ac.write(value));
    }
    hash.len += @intCast(writer.byteLen());
    return hash;
}

/// Decodes a ThumbHash to an RGBA image.
///
/// RGB not premultiplied by A. Returns the width, height, and pixels of
/// the rendered placeholder image. An error will be returned if the input is
/// too short.
pub fn decodeRGBA(gpa: Allocator, bytes: []const u8) Error!Image {
    const hash = try Hash.fromSlice(bytes);
    return decodeRGBAHash(gpa, &hash);
}

fn decodeRGBAHash(gpa: Allocator, hash: *const Hash) error{OutOfMemory}!Image {
    const header = hash.header();
    const num_x, const num_y = hash.lumaSize();

    // Must stay in the order they were written: L, P, Q, A
    var reader = hash.ac();
    const luma = decodeChannel(
        &reader,
        quantizer_luma_average.read(header.luma_average),
        quantizer_luma_ac_scale.read(header.luma_ac_scale),
        @max(3, num_x),
        @max(3, num_y),
    );
    const chroma_yb = decodeChannel(
        &reader,
        quantizer_chroma_average.read(header.chroma_yb_average),
        quantizer_chroma_ac_scale.read(header.chroma_yb_ac_scale) * saturation_boost,
        3,
        3,
    );
    const chroma_rg = decodeChannel(
        &reader,
        quantizer_chroma_average.read(header.chroma_rg_average),
        quantizer_chroma_ac_scale.read(header.chroma_rg_ac_scale) * saturation_boost,
        3,
        3,
    );
    const alpha: ?DecodedChannel = if (hash.alpha()) |stored| decodeChannel(
        &reader,
        quantizer_alpha.read(stored.average),
        quantizer_alpha.read(stored.ac_scale),
        5,
        5,
    ) else null;

    const ratio = aspectRatioHash(hash);
    const width: u32, const height: u32 = switch (header.orientation) {
        .landscape => .{ decoded_long_side, @round(decoded_long_side / ratio) },
        .portrait => .{ @round(decoded_long_side * ratio), decoded_long_side },
    };

    const cos_x, const cos_y = if (!options.precompute_cosine_table) .{ cosineTable(decoded_long_side, width), cosineTable(decoded_long_side, height) } else cos: {
        const decode_cos = comptime blk: {
            @setEvalBranchQuota(10_000);
            var tables: [decoded_long_side + 1]CosineTable(decoded_long_side) = undefined;
            for (1..decoded_long_side + 1) |side| tables[side] = cosineTable(decoded_long_side, side);
            break :blk tables;
        };

        break :cos .{ decode_cos[width], decode_cos[height] };
    };

    const rgba = try gpa.alloc(u8, width * height * 4);
    errdefer gpa.free(rgba);

    for (0..height) |y| {
        for (0..width) |x| {
            const r, const g, const b = lpqToRGB(
                luma.at(x, y, &cos_x, &cos_y),
                chroma_yb.at(x, y, &cos_x, &cos_y),
                chroma_rg.at(x, y, &cos_x, &cos_y),
            );
            const a = if (alpha) |channel| channel.at(x, y, &cos_x, &cos_y) else 1;

            const idx = (x + y * width) * 4;
            for (rgba[idx..][0..4], [4]f32{ r, g, b, a }) |*out, value| {
                out.* = @trunc(std.math.clamp(value, 0, 1) * 255);
            }
        }
    }
    return .{ .width = width, .height = height, .rgba = rgba };
}

/// Extracts the average color from a ThumbHash.
///
/// Returns the RGBA values where each value ranges from 0 to 1. RGB not premultiplied by A.
/// An error will be returned if the input is too short.
pub fn averageRGBA(bytes: []const u8) Error![4]f32 {
    const hash = try Hash.fromSlice(bytes);
    return averageRGBAHash(&hash);
}
fn averageRGBAHash(hash: *const Hash) [4]f32 {
    const header = hash.header();

    const r, const g, const b = lpqToRGB(
        quantizer_luma_average.read(header.luma_average),
        quantizer_chroma_average.read(header.chroma_yb_average),
        quantizer_chroma_average.read(header.chroma_rg_average),
    );
    const alpha: f32 = if (hash.alpha()) |stored| quantizer_alpha.read(stored.average) else 1;
    return .{ r, g, b, alpha };
}

/// Extracts the approximate aspect ratio of the original image.
///
/// An error will be returned if the input is too short.
pub fn aspectRatio(bytes: []const u8) Error!f32 {
    const hash = try Hash.fromSlice(bytes);
    return aspectRatioHash(&hash);
}
fn aspectRatioHash(hash: *const Hash) f32 {
    const num_x, const num_y = hash.lumaSize();
    return @as(f32, @floatFromInt(num_x)) / @as(f32, @floatFromInt(num_y));
}

//

// Your math, shared with the decoder
fn lpqToRGB(luma: f32, chroma_yb: f32, chroma_rg: f32) [3]f32 {
    const b = luma - 2.0 / 3.0 * chroma_yb;
    const r = (3 * luma - b + chroma_rg) / 2;
    const g = r - chroma_rg;
    return .{ std.math.clamp(r, 0, 1), std.math.clamp(g, 0, 1), std.math.clamp(b, 0, 1) };
}

/// Frequencies the cosine tables cover: the largest luminance grid side (opaque images).
const freq_count = 7;
/// largest input side
const max_side = 100;
/// The most AC coefficients any channel has: luminance on a square, opaque image.
const max_channel_ac = acCoefficientCount(freq_count, freq_count);
/// Longest side of a decoded image
const decoded_long_side = 32;
/// Makes up for saturation lost to quantization
const saturation_boost = 1.25;

fn CosineTable(comptime len: u32) type {
    return [freq_count][len]f32;
}

const EncodedChannel = struct {
    average: f32,
    ac_scale: f32,
    ac: [max_channel_ac]f32,
    ac_len: u8,
};

fn cosineTable(comptime len: u32, side: u32) CosineTable(len) {
    var table: CosineTable(len) = undefined;
    const step: f32 = std.math.pi / @as(f32, @floatFromInt(side));
    for (0..freq_count) |freq| {
        const freq_f: f32 = @floatFromInt(freq);
        for (0..side) |pos| {
            const center: f32 = @as(f32, @floatFromInt(pos)) + 0.5;
            table[freq][pos] = @cos(step * freq_f * center);
        }
    }
    return table;
}

fn encodeChannel(
    channel: []const f32,
    width: u32,
    height: u32,
    num_x: u32,
    num_y: u32,
    cos_x: *const CosineTable(max_side),
    cos_y: *const CosineTable(max_side),
) EncodedChannel {
    var out: EncodedChannel = .{ .average = 0, .ac_scale = 0, .ac = undefined, .ac_len = 0 };
    const pixel_count: f32 = @floatFromInt(width * height);

    var freq_y: u32 = 0;
    while (freq_y < num_y) : (freq_y += 1) {
        var freq_x: u32 = 0;
        while (freq_x * num_y < num_x * (num_y - freq_y)) : (freq_x += 1) {
            var coefficient: f32 = 0;
            for (0..height) |y| {
                const cos_row = cos_y[freq_y][y];
                for (0..width) |x| {
                    coefficient += channel[x + y * width] * cos_x[freq_x][x] * cos_row;
                }
            }
            coefficient /= pixel_count;

            if (freq_x == 0 and freq_y == 0) {
                out.average = coefficient;
            } else {
                out.ac[out.ac_len] = coefficient;
                out.ac_len += 1;
                out.ac_scale = @max(out.ac_scale, @abs(coefficient));
            }
        }
    }

    if (out.ac_scale > 0) {
        for (out.ac[0..out.ac_len]) |*value| value.* = 0.5 + 0.5 / out.ac_scale * value.*;
    }
    return out;
}

const DecodedChannel = struct {
    average: f32,
    ac: [max_channel_ac]f32,
    num_x: u32,
    num_y: u32,

    /// The channel's value at one pixel
    fn at(
        self: *const DecodedChannel,
        x: usize,
        y: usize,
        cos_x: *const CosineTable(decoded_long_side),
        cos_y: *const CosineTable(decoded_long_side),
    ) f32 {
        var value = self.average;
        var ac_index: u32 = 0;
        var freq_y: u32 = 0;
        while (freq_y < self.num_y) : (freq_y += 1) {
            const cos_row = cos_y[freq_y][y] * 2;
            var freq_x: u32 = if (freq_y == 0) 1 else 0; // 0,0 is the average
            while (freq_x * self.num_y < self.num_x * (self.num_y - freq_y)) : (freq_x += 1) {
                value += self.ac[ac_index] * cos_x[freq_x][x] * cos_row;
                ac_index += 1;
            }
        }
        return value;
    }
};

fn decodeChannel(reader: *Hash.AcNibbleReader, average: f32, ac_scale: f32, num_x: u32, num_y: u32) DecodedChannel {
    var out: DecodedChannel = .{ .average = average, .ac = undefined, .num_x = num_x, .num_y = num_y };
    for (out.ac[0..acCoefficientCount(num_x, num_y)]) |*value| {
        value.* = (2 * quantizer_ac.read(reader.next()) - 1) * ac_scale;
    }
    return out;
}

fn Quantizer(comptime T: type, comptime factor: f32, comptime offset: f32) type {
    return struct {
        fn write(value: f32) T {
            return std.math.lossyCast(T, @round(offset + factor * value));
        }
        fn read(stored: T) f32 {
            return @as(f32, @floatFromInt(stored)) / factor - offset / factor;
        }
    };
}

/// 0..1
const quantizer_luma_average = Quantizer(@FieldType(Hash.Header, "luma_average"), 63, 0);
/// -1..1, both chroma channels
const quantizer_chroma_average = Quantizer(@FieldType(Hash.Header, "chroma_yb_average"), 31.5, 31.5);
/// 0..1
const quantizer_luma_ac_scale = Quantizer(@FieldType(Hash.Header, "luma_ac_scale"), 31, 0);
/// 0..1, both chroma channels
const quantizer_chroma_ac_scale = Quantizer(@FieldType(Hash.Header, "chroma_yb_ac_scale"), 63, 0);
/// 0..1, the alpha byte's average and AC scale
const quantizer_alpha = Quantizer(@FieldType(Hash.Alpha, "average"), 15, 0);
/// 0..1, each AC value after encodeChannel's normalisation
const quantizer_ac = Quantizer(u4, 15, 0);

// png

fn rgbaToPng(gpa: Allocator, width: u32, height: u32, rgba: []const u8) Error![]u8 {
    if (width == 0 or height == 0) return Error.BadInput;
    if (@as(u128, width) * height * 4 != rgba.len) return Error.BadInput;

    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    writePng(&out.writer, width, height, rgba) catch return Error.OutOfMemory;
    return out.toOwnedSlice();
}

fn writePng(out: *Io.Writer, width: u32, height: u32, rgba: []const u8) Io.Writer.Error!void {
    try out.writeAll("\x89PNG\r\n\x1a\n");

    const ihdr = try beginChunk(out, "IHDR");
    try out.writeInt(u32, width, .big);
    try out.writeInt(u32, height, .big);
    try out.writeAll(&.{
        8, // bits per channel
        6, // RGBA
        0, // deflate
        0, // standard filters
        0, // not interlaced
    });
    try endChunk(out, ihdr);

    const idat = try beginChunk(out, "IDAT");
    var buffer: [decoded_long_side * (1 + decoded_long_side * 4)]u8 = undefined; // fits a decoded image in one block
    var zlib: std.compress.flate.Compress.Raw = try .init(out, &buffer, .zlib);
    const row_len = rgba.len / height;
    var rows = std.mem.window(u8, rgba, row_len, row_len);
    while (rows.next()) |row| {
        try zlib.writer.writeByte(0); // no filter
        try zlib.writer.writeAll(row);
    }
    try zlib.finish();
    try endChunk(out, idat);

    try endChunk(out, try beginChunk(out, "IEND"));
}

/// Returns where the chunk starts, for endChunk.
fn beginChunk(out: *Io.Writer, name: *const [4]u8) Io.Writer.Error!usize {
    const start = out.end;
    try out.writeInt(u32, 0, .big); // length, filled in by endChunk
    try out.writeAll(name);
    return start;
}

fn endChunk(out: *Io.Writer, start: usize) Io.Writer.Error!void {
    const chunk = out.buffered()[start..];
    std.mem.writeInt(u32, chunk[0..4], @intCast(chunk.len - 8), .big);
    try out.writeInt(u32, std.hash.Crc32.hash(chunk[4..]), .big);
}

// Fuzzing. `zig build test` runs each of these once. To keep going: zig build test --fuzz --release=safe

test "fuzz hashes" {
    try std.testing.fuzz({}, fuzzHash, .{});
}

/// Hashes can come from anywhere, so any bytes have to either be rejected or decode safely.
fn fuzzHash(_: void, smith: *std.testing.Smith) !void {
    const gpa = std.testing.allocator;
    var buf: [max_hash_len + 5]u8 = undefined;
    const bytes = buf[0..smith.slice(&buf)];
    const hash = Hash.fromSlice(bytes) catch |err| return std.testing.expectEqual(Error.BadHash, err);

    const url = try hash.toDataUrl(gpa, gpa);
    gpa.free(url);
    for (hash.averageRGBA()) |channel| try std.testing.expect(channel >= 0 and channel <= 1);
    const ratio = hash.aspectRatio();
    try std.testing.expect(ratio >= 1.0 / 7.0 and ratio <= 7);
}

test "fuzz images" {
    try std.testing.fuzz({}, fuzzImage, .{});
}

/// Every valid image has to give a hash that we accept ourselves.
fn fuzzImage(_: void, smith: *std.testing.Smith) !void {
    const gpa = std.testing.allocator;
    const width = smith.valueRangeAtMost(u32, 1, 100);
    const height = smith.valueRangeAtMost(u32, 1, 100);

    // A few pixels repeated, since fuzzing all 10,000 would be slow
    var tile: [16][4]u8 = undefined;
    smith.bytes(@ptrCast(&tile));
    const tile_len = smith.valueRangeAtMost(u32, 1, tile.len);

    const pixels = try gpa.alloc([4]u8, width * height);
    defer gpa.free(pixels);
    for (pixels, 0..) |*pixel, i| pixel.* = tile[i % tile_len];

    const hash = try encodeRGBA(gpa, width, height, @ptrCast(pixels));
    _ = try Hash.fromSlice(hash.slice());
    const url = try hash.toDataUrl(gpa, gpa);
    gpa.free(url);
}
