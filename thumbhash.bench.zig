const std = @import("std");
const builtin = @import("builtin");
const thumbhash = @import("thumbhash");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const sample_count = 50;
const sample_ns = 10 * std.time.ns_per_ms;

const Image = struct { name: []const u8, width: u32, height: u32, has_alpha: bool };

const images = [_]Image{
    .{ .name = "square", .width = 100, .height = 100, .has_alpha = false },
    .{ .name = "square, alpha", .width = 100, .height = 100, .has_alpha = true },
    .{ .name = "book cover", .width = 67, .height = 100, .has_alpha = false },
    .{ .name = "small", .width = 32, .height = 32, .has_alpha = false },
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // Same setup as a caller with a fixed buffer, so the allocator isn't what gets measured
    var fixed: std.heap.FixedBufferAllocator = .init(try arena.alloc(u8, 1 << 20));

    var cpu_buffer: [4096]u8 = undefined;
    std.debug.print("\nRelease: {t}, {s}\n{s:<24}{s:>12}{s:>12}{s:>12}\n", .{ builtin.mode, cpuName(init.io, &cpu_buffer), "", "encode", "decode", "data URL" });
    for (images) |image| {
        const rgba = try noisyGradient(arena, image);
        const hash = try thumbhash.encodeRGBA(arena, image.width, image.height, rgba);

        var label: [32]u8 = undefined;
        std.debug.print("{s:<24}", .{try std.mem.print(&label, "{s} {d}x{d}", .{ image.name, image.width, image.height })});
        for ([_]u64{
            try measure(init.io, &fixed, encode, .{ image, rgba }),
            try measure(init.io, &fixed, decodeRGBA, .{hash}),
            try measure(init.io, &fixed, toDataUrl, .{hash}),
        }) |ns| {
            std.debug.print("{s:>12}", .{try std.mem.print(&label, "{f}", .{Io.Duration.fromNanoseconds(ns)})});
        }
        std.debug.print("\n", .{});
    }
}

fn cpuName(io: Io, buffer: []u8) []const u8 {
    return linuxCpuName(io, buffer) catch null orelse builtin.cpu.model.name;
}

fn linuxCpuName(io: Io, buffer: []u8) !?[]const u8 {
    if (builtin.os.tag != .linux) return null;

    const file = try Io.Dir.cwd().openFile(io, "/proc/cpuinfo", .{});
    defer file.close(io);
    var reader = file.readerStreaming(io, buffer); // /proc files say they are empty, so they can't be read by size
    while (try reader.interface.takeDelimiter('\n')) |line| {
        const value = std.mem.cutPrefix(u8, line, "model name") orelse continue;
        return std.mem.trim(u8, value, "\t :");
    }
    return null;
}

fn encode(gpa: Allocator, image: Image, rgba: []const u8) !thumbhash.Hash {
    return thumbhash.encodeRGBA(gpa, image.width, image.height, rgba);
}

fn toDataUrl(gpa: Allocator, hash: thumbhash.Hash) ![]const u8 {
    return hash.toDataUrl(gpa, gpa);
}

fn decodeRGBA(gpa: Allocator, hash: thumbhash.Hash) !thumbhash.Image {
    return hash.decodeRGBA(gpa);
}

/// Median nanoseconds per call
fn measure(io: Io, fixed: *std.heap.FixedBufferAllocator, comptime function: anytype, args: anytype) !u64 {
    var calls: u64 = 1;
    while (try time(io, fixed, function, args, calls) < sample_ns) calls *= 2;

    var samples: [sample_count]u64 = undefined;
    for (&samples) |*sample| sample.* = try time(io, fixed, function, args, calls) / calls;
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    return samples[sample_count / 2];
}

fn time(io: Io, fixed: *std.heap.FixedBufferAllocator, comptime function: anytype, args: anytype, calls: u64) !u64 {
    const start = Io.Clock.awake.now(io);
    for (0..calls) |_| {
        fixed.reset();
        const result = try @call(.never_inline, function, .{fixed.allocator()} ++ args);
        std.mem.doNotOptimizeAway(&result);
    }
    return @intCast(start.durationTo(Io.Clock.awake.now(io)).toNanoseconds());
}

fn noisyGradient(gpa: Allocator, image: Image) ![]u8 {
    var prng: std.Random.DefaultPrng = .init(0);
    const rgba = try gpa.alloc(u8, image.width * image.height * 4);
    for (0..image.height) |y| for (0..image.width) |x| {
        const noise = prng.random().uintLessThan(u8, 32);
        rgba[(x + y * image.width) * 4 ..][0..4].* = .{
            @intCast(x * 2 + noise),
            @intCast(y * 2 + noise),
            128,
            if (image.has_alpha) @intCast(255 - x) else 255,
        };
    };
    return rgba;
}
