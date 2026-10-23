const std = @import("std");

const Translator = @import("translate_c").Translator;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const shared = b.option(bool, "shared", "Link against shared GLFW.");

    const build_options = b.addOptions();
    // const use_zig_shaders = b.option(bool, "zig-shader", "Use Zig shaders instead of Slang") orelse false;
    const use_zig_shaders = false;
    build_options.addOption(bool, "zig_shader", use_zig_shaders);

    const translate_c = b.dependency("translate_c", .{});

    const stb_image_header: Translator = .init(translate_c, .{
        .c_source_file = b.dependency("stb", .{}).path("stb_image.h"),
        .target = target,
        .optimize = optimize,
    });

    const c_dep_impl = b.addLibrary(.{
        .root_module = b.createModule(.{
            .link_libc = true,
            .target = target,
            .optimize = optimize,
        }),
        .name = "c_deps_impl",
    });

    c_dep_impl.root_module.addCSourceFile(.{ .file = b.addWriteFiles().add("stb_image.c",
        \\#define STB_IMAGE_IMPLEMENTATION
        \\#include "stb_image.h"
    ) });
    c_dep_impl.root_module.addIncludePath(b.dependency("stb", .{}).path(""));

    const exe = b.addExecutable(.{
        .name = "zig_vulkan_learning",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "stb_image",
                .module = stb_image_header.mod,
            }},
        }),
    });

    exe.root_module.addOptions("build_options", build_options);
    exe.root_module.linkLibrary(c_dep_impl);

    const zig_obj = b.dependency("obj", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("obj", zig_obj.module("obj"));

    const zig_glm = b.dependency("zig_glm", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("glm", zig_glm.module("zig_glm"));

    const vulkan = b.dependency("vulkan", .{
        .registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml"),
    }).module("vulkan-zig");
    exe.root_module.addImport("vulkan", vulkan);

    const zglfw = b.addModule("glfw", .{
        .root_source_file = b.path("src/glfw.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{
            .name = "vulkan",
            .module = vulkan,
        }},
    });

    zglfw.addImport("vulkan", vulkan);
    exe.root_module.addImport("glfw", zglfw);

    if (target.result.os.tag != .emscripten) {
        const glfw = b.dependency("glfw", .{
            .target = target,
            .optimize = optimize,
            .shared = shared,
        });
        exe.root_module.linkLibrary(glfw.artifact("glfw"));
    }
    exe.root_module.addImport("vulkan", vulkan);

    // zig shader currently doesn't compile to valid SPIR-V
    compileShaders(b, use_zig_shaders, zig_glm.module("zig_glm"));
    copyAssets(b);

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.setCwd(b.path("zig-out/bin"));
    run_cmd.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}

fn compileShaders(b: *std.Build, use_zig_shaders: bool, glm: *std.Build.Module) void {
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
                    .imports = &.{.{ .name = "glm", .module = glm }},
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

fn copyAssets(b: *std.Build) void {
    copyTextures(b);
    copyModels(b);
}

fn copyTextures(b: *std.Build) void {
    const install = b.getInstallStep();
    const install_textures = b.addInstallDirectory(.{
        .source_dir = b.path("src/textures"),
        .install_dir = .{ .bin = {} },
        .install_subdir = "textures",
    });

    install.dependOn(&install_textures.step);
}

fn copyModels(b: *std.Build) void {
    const install = b.getInstallStep();
    const install_textures = b.addInstallDirectory(.{
        .source_dir = b.path("src/models"),
        .install_dir = .{ .bin = {} },
        .install_subdir = "models",
    });

    install.dependOn(&install_textures.step);
}
