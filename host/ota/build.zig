const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const c = b.addTranslateC(.{
        .root_source_file = b.path("../../lib/ota/ota_tx.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    c.addIncludePath(b.path("../../lib/packet"));

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addImport("c", c.createModule());
    mod.addIncludePath(b.path("../../lib/packet"));
    mod.addIncludePath(b.path("../../lib/ota"));
    mod.addCSourceFiles(.{
        .root = b.path("../../lib"),
        .files = &.{ "packet/packet.c", "ota/ota.c", "ota/ota_tx.c" },
        .flags = &.{"-std=c2x"},
    });

    const exe = b.addExecutable(.{ .name = "ota", .root_module = mod });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/ihex.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Test the hex reader").dependOn(&b.addRunArtifact(tests).step);
}
