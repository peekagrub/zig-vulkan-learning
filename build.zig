const std = @import("std");

const Translator = @import("translate_c").Translator;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const translate_c = b.dependency("translate_c", .{});

    const stb_image_header: Translator = .init(translate_c, .{
        .c_source_file = b.dependency("stb", .{}).path("stb_image.h"),
        .target = target,
        .optimize = .debug,
    });

    const c_dep_impl = b.addLibrary(.{
        .root_module = b.createModule(.{
            .link_libc = true,
            .target = target,
            .optimize = optimize,
        }),
        .linkage = .static,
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

    exe.root_module.linkLibrary(c_dep_impl);

    const zig_glm = b.dependency("zig_glm", .{});
    exe.root_module.addImport("glm", zig_glm.module("zig_glm"));

    const vulkan = b.dependency("vulkan", .{
        .registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml"),
        .target = b.resolveTargetQuery(.{}),
        .optimize = .debug,
    }).module("vulkan-zig");
    exe.root_module.addImport("vulkan", vulkan);

    const glfw = b.dependency("glfw", .{
        .target = target,
        .optimize = optimize,
        .shared = false,
    });
    exe.root_module.linkLibrary(glfw.artifact("glfw"));

    const obj = b.dependency("obj", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("obj", obj.module("obj"));

    compileShaders(b, exe.root_module, optimize != .debug);
    copyAssets(b);

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.setCwd(b.path("zig-out/bin"));
    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());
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
    const install_models = b.addInstallDirectory(.{
        .source_dir = b.path("src/models"),
        .install_dir = .{ .bin = {} },
        .install_subdir = "models",
    });

    install.dependOn(&install_models.step);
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
        "-g",
        "-O2",
        "-entry",
        "vertMain",
        "-entry",
        "fragMain",
        "-entry",
        "compMain",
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
