const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const shared = b.option(bool, "shared", "Link against shared GLFW.");

    const exe = b.addExecutable(.{
        .name = "zig_vulkan_learning",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });

    const zlm = b.dependency("zlm", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("glm", zlm.module("zlm"));

    const vulkan = b.dependency("vulkan", .{
        .registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml"),
    }).module("vulkan-zig");
    exe.root_module.addImport("vulkan", vulkan);

    const zglfw = b.dependency("zglfw", .{
        .target = target,
        .optimize = optimize,
        .import_vulkan = true,
        .shared = shared,
    });

    const zglfw_mod = zglfw.module("root");
    zglfw_mod.addImport("vulkan", vulkan);
    exe.root_module.addImport("glfw", zglfw_mod);

    if (target.result.os.tag != .emscripten) {
        const glfw = b.dependency("glfw", .{
            .target = target,
            .optimize = optimize,
            .shared = shared,
        });
        exe.root_module.linkLibrary(glfw.artifact("glfw3"));
    }

    compile_shaders(b, exe.root_module, optimize);

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());

    run_step.dependOn(&run_cmd.step);

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
}

fn compile_shaders(b: *std.Build, module: *std.Build.Module, optimize: std.builtin.OptimizeMode) void {
    const vert_cmd = b.addSystemCommand(&.{
        "glslc",
        "--target-env=vulkan1.2",
        switch (optimize) {
            .ReleaseFast => "-O",
            .ReleaseSafe => "-O",
            .ReleaseSmall => "-Os",
            .Debug => "-O0",
        },
        "-fshader-stage=vert",
        "-o",
    });
    const vert_spv = vert_cmd.addOutputFileArg("vert.spv");
    vert_cmd.addFileArg(b.path("src/shaders/shader.vert"));

    const frag_cmd = b.addSystemCommand(&.{
        "glslc",
        "--target-env=vulkan1.2",
        switch (optimize) {
            .ReleaseFast => "-O",
            .ReleaseSafe => "-O",
            .ReleaseSmall => "-Os",
            .Debug => "-O0",
        },
        "-fshader-stage=frag",
        "-o",
    });
    const frag_spv = frag_cmd.addOutputFileArg("frag.spv");
    frag_cmd.addFileArg(b.path("src/shaders/shader.frag"));

    module.addAnonymousImport("vertex_shader", .{ .root_source_file = vert_spv });
    module.addAnonymousImport("fragment_shader", .{
        .root_source_file = frag_spv,
    });
}
