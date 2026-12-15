const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const computed_table = b.option(bool, "decode_table", "Precompute the cosine values used when decoding an image, adds about 30kb (defaults to true)") orelse true;
    const options = b.addOptions();
    options.addOption(bool, "precompute_cosine_table", computed_table);

    _ = b.addModule("root", .{
        .root_source_file = b.path("thumbhash.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "options", .module = options.createModule() },
        },
    });

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("thumbhash.test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "options", .module = options.createModule() }},
        }),
    });
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    const bench_step = b.step("bench", "Run benchmarks");
    var previous: ?*std.Build.Step = null;
    for ([_]std.builtin.OptimizeMode{ .ReleaseSafe, .ReleaseFast }) |mode| {
        const bench = b.addExecutable(.{
            .name = b.fmt("bench-{s}", .{@tagName(mode)}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("thumbhash.bench.zig"),
                .target = target,
                .optimize = mode,
                .imports = &.{.{
                    .name = "thumbhash",
                    .module = b.createModule(.{
                        .root_source_file = b.path("thumbhash.zig"),
                        .target = target,
                        .optimize = mode,
                        .imports = &.{.{ .name = "options", .module = options.createModule() }},
                    }),
                }},
            }),
        });
        const run_bench = b.addRunArtifact(bench);
        run_bench.has_side_effects = true; // never cached
        // One at a time, so they don't slow each other down
        if (previous) |step| run_bench.step.dependOn(step);
        previous = &run_bench.step;
        bench_step.dependOn(&run_bench.step);
    }
}
