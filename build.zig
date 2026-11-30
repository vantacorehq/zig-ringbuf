const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const module = b.addModule("ringbuf", .{
        .root_source_file = b.path("src/root.zig"),
    });

    const bench = b.addExecutable(.{
        .name = "zig-ringbuf-bench",
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    bench.root_module.addImport("root.zig", module);
    b.installArtifact(bench);

    const bench_step = b.step("bench", "Run ring buffer and arena microbenchmarks");
    bench_step.dependOn(&b.addRunArtifact(bench).step);

    const tests = b.addTest(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
