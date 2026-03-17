const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const use_zig_shaders = b.option(bool, "zig-shader", "Use Zig shaders instead of GLSL") orelse false;

    const exe = b.addExecutable(.{
        .name = "zig_vulkan_learning",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });

    const vulkan = b.dependency("vulkan", .{
        .registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml"),
    }).module("vulkan-zig");
    exe.root_module.addImport("vulkan", vulkan);

    const zglfw = b.dependency("zglfw", .{
        .target = target,
        .optimize = optimize,
        .import_vulkan = true,
        .shared = true,
    });

    const zglfw_mod = zglfw.module("root");
    zglfw_mod.addImport("vulkan", vulkan);
    exe.root_module.addImport("glfw", zglfw_mod);

    if (target.result.os.tag != .emscripten) {
        exe.root_module.linkLibrary(zglfw.artifact("glfw"));
    }

    compile_shaders(b, exe.root_module, optimize, use_zig_shaders);

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());

    run_step.dependOn(&run_cmd.step);

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
}

fn compile_shaders(b: *std.Build, module: *std.Build.Module, optimize: std.builtin.OptimizeMode, use_zig_shaders: bool) void {
    const spirv_obj = blk: {
        if (use_zig_shaders) {
            const spirv_target = b.resolveTargetQuery(.{
                .cpu_arch = .spirv32,
                .os_tag = .vulkan,
                .cpu_model = .{ .explicit = &std.Target.spirv.cpu.vulkan_v1_2 },
                .ofmt = .spirv,
            });

            const vert_spv = b.addObject(.{
                .name = "vertex_shader",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("src/shaders/vertex.zig"),
                    .target = spirv_target,
                    .optimize = optimize,
                }),
                .use_llvm = false,
            });

            const frag_spv = b.addObject(.{
                .name = "fragment_shader",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("src/shaders/fragment.zig"),
                    .target = spirv_target,
                    .optimize = optimize,
                }),
                .use_llvm = false,
            });

            break :blk .{ vert_spv.getEmittedBin(), frag_spv.getEmittedBin() };
        } else {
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

            break :blk .{ vert_spv, frag_spv };
        }
    };

    module.addAnonymousImport("vertex_shader", .{
        .root_source_file = spirv_obj.@"0",
    });
    module.addAnonymousImport("fragment_shader", .{
        .root_source_file = spirv_obj.@"1",
    });
}
