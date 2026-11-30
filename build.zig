const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Public package module: consumers resolve this with dep.module("ringbuf").
    const library = b.addModule("ringbuf", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const bench_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    bench_module.addImport("ringbuf", library);

    const bench = b.addExecutable(.{
        .name = "zig-ringbuf-bench",
        .root_module = bench_module,
    });
    b.installArtifact(bench);

    const bench_step = b.step("bench", "Run single-thread and concurrent benchmarks");
    bench_step.dependOn(&b.addRunArtifact(bench).step);

    const tests = b.addTest(.{
        .root_module = library,
    });
    const test_step = b.step("test", "Run unit and concurrency stress tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
