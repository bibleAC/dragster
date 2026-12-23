const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const display = b.option(Display, "display", "window system (default wayland)") orelse .wayland;

    const ray = b.dependency("raylib", .{
        .target = target,
        .optimize = .ReleaseFast,
        .raudio = false,
        .rmodels = false,
        .linux_display_backend = switch (display) {
            .wayland => "Wayland",
            .x11 => "X11",
        },
    });

    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    c.addIncludePath(b.path("../../lib/linedet"));
    c.addIncludePath(b.path("../../lib/runlog"));

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addImport("c", c.createModule());
    mod.addImport("raylib", ray.module("raylib"));
    mod.addImport("rlgl", ray.module("rlgl"));
    mod.linkLibrary(ray.artifact("raylib"));
    mod.addIncludePath(b.path("../../lib/linedet"));
    mod.addCSourceFiles(.{
        .root = b.path("../../lib"),
        .files = &.{"linedet/linedet.c"},
        .flags = &.{ "-std=c11", "-O2" },
    });
    mod.linkSystemLibrary("m", .{});

    const exe = b.addExecutable(.{ .name = "zview", .root_module = mod });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    run.setCwd(b.path("../.."));
    b.step("run", "Run zview from dragster/").dependOn(&run.step);
}

const Display = enum { wayland, x11 };
