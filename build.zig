const std = @import("std");

fn stepWebview(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libcpp = true,
    });
    mod.addCSourceFile(.{ .file = b.path("lib/webview/webview.cc"), .flags = &.{} });
    mod.addIncludePath(b.path("lib"));
    mod.linkSystemLibrary("gtk+-3.0", .{});
    mod.linkSystemLibrary("webkit2gtk-4.1", .{});
    return b.addLibrary(.{
        .name = "webview",
        .linkage = .static,
        .root_module = mod,
    });
}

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

    exe.root_module.addIncludePath(b.path("lib"));
    exe.root_module.linkLibrary(stepWebview(b, target, optimize));

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
