const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zmd_mod = b.addModule("zmd", .{
        .root_source_file = b.path("lib/zmd/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "marz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zmd", .module = zmd_mod },
            },
        }),
    });

    // webview (C++) + host GUI libraries
    exe.root_module.addIncludePath(b.path("lib"));
    exe.root_module.addCSourceFile(.{
        .file = b.path("lib/webview/webview.cc"),
        .flags = &.{},
    });
    exe.root_module.link_libcpp = true;
    exe.root_module.linkSystemLibrary("gtk+-3.0", .{});
    exe.root_module.linkSystemLibrary("webkit2gtk-4.1", .{});

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
