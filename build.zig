const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const build_options = b.addOptions();

    const shared = b.option(bool, "shared", "Link against shared GLFW.");

    const use_zig_shaders = b.option(bool, "zig-shader", "Use Zig shaders instead of GLSL") orelse false;
    build_options.addOption(bool, "zig_shader", use_zig_shaders);

    const exe = b.addExecutable(.{
        .name = "zig_vulkan_learning",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    exe.root_module.addOptions("build_options", build_options);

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
    exe.root_module.addImport("vulkan", vulkan);

    compileShaders(b, use_zig_shaders);

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.setCwd(b.path("zig-out/bin"));

    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
}

fn compileShaders(b: *std.Build, use_zig_shaders: bool) void {
    const shader_install = blk: {
        if (use_zig_shaders) {
            const spirv_target = b.resolveTargetQuery(.{
                .cpu_arch = .spirv32,
                .os_tag = .vulkan,
                .cpu_model = .{ .explicit = &std.Target.spirv.cpu.vulkan_v1_2 },
                .ofmt = .spirv,
            });

            const shader_spriv = b.addObject(.{
                .name = "",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("src/shaders/shader.zig"),
                    .target = spirv_target,
                }),
                .use_llvm = false,
            });

            break :blk b.addInstallBinFile(shader_spriv.getEmittedBin(), "shaders/zig.spv");
        } else {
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

            const shader_install = b.addInstallBinFile(shader_spriv, "shaders/slang.spv");

            shader_install.step.dependOn(&shader_cmd.step);

            break :blk shader_install;
        }
    };
    b.getInstallStep().dependOn(&shader_install.step);
}
