const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "zig_vulkan_learning",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const zig_glm = b.dependency("zig_glm", .{});
    exe.root_module.addImport("glm", zig_glm.module("zig_glm"));

    const vulkan = b.dependency("vulkan", .{
        .registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml"),
        .target = b.resolveTargetQuery(.{}),
        .optimize = .fast,
    }).module("vulkan-zig");
    exe.root_module.addImport("vulkan", vulkan);

    const glfw = b.dependency("glfw", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.linkLibrary(glfw.artifact("glfw"));

    compileShaders(b, exe.root_module, optimize != .debug);

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.setCwd(b.path("zig-out/bin"));
    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());
}

fn compileShaders(b: *std.Build, module: *std.Build.Module, embed: bool) void {
    const shader_cmd = b.addSystemCommand(&.{
        "slangc",
        "-target",
        "spirv",
        "-profile",
        "spirv_1_4",
        "-emit-spirv-directly",
        "-fvk-use-entrypoint-name",
        "-entry",
        "vertMain",
        "-entry",
        "fragMain",
        "-o",
    });
    const shader_spriv = shader_cmd.addOutputFileArg("slang.spv");
    shader_cmd.addFileArg(b.path("src/shaders/shader.slang"));

    if (embed) {
        module.addAnonymousImport("shader", .{
            .root_source_file = shader_spriv,
        });
    } else {
        const install = b.addInstallBinFile(shader_spriv, "shaders/slang.spv");
        install.step.dependOn(&shader_cmd.step);
        b.getInstallStep().dependOn(&install.step);
    }
}
