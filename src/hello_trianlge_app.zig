const std = @import("std");
const debug = std.debug;

const vk = @import("vulkan");
const glfw = @import("glfw");

extern fn glfwInitVulkanLoader(loader: vk.PfnGetInstanceProcAddr) void;

pub const HelloTriangleApp = struct {
    const Self = @This();

    window: *glfw.Window,
    vkb: vk.BaseWrapper,

    pub fn init(width: u16, height: u16, name: [:0]const u8) !Self {
        var self: Self = undefined;

        vk_loader.init();
        if (!vk_loader.available) {
            return error.NoVulkan;
        }

        try self.initWindow(width, height, name);
        errdefer self.deinitWindow();

        try self.initVulkan();
        errdefer self.deinitVulkan();

        return self;
    }

    fn initWindow(self: *Self, width: u16, height: u16, name: [:0]const u8) !void {
        glfwInitVulkanLoader(vk_loader.getInstanceProcAddress.?);

        try glfw.init();

        if (!glfw.isVulkanSupported()) {
            std.log.err("GLFW could not find vulkan\n", .{});
            return error.NoVulkan;
        }

        glfw.windowHint(.client_api, .no_api);
        glfw.windowHint(.resizable, false);

        self.window = try glfw.Window.create(@intCast(width), @intCast(height), name, null, null);
    }

    fn initVulkan(self: *Self) !void {
        self.vkb = .load(getInstanceProcAddress);
    }

    pub fn run(self: Self) void {
        std.log.info("Running app\n", .{});

        while (!self.window.shouldClose()) {
            glfw.pollEvents();
        }
    }

    pub fn deinit(self: Self) void {
        self.deinitVulkan();
        self.deinitWindow();
    }

    fn deinitWindow(self: Self) void {
        self.window.destroy();

        glfw.terminate();
    }

    fn deinitVulkan(self: Self) void {
        vk_loader.deinit();
        _ = self; // autofix
    }
};

const VulkanLoaderState = struct {
    const Self = @This();

    available: bool = false,
    handle: ?*anyopaque = undefined,
    getInstanceProcAddress: ?vk.PfnGetInstanceProcAddr = null,

    fn init(self: *Self) void {
        self.handle = std.c.dlopen("libvulkan.so.1", .{
            .LAZY = true,
        });

        self.getInstanceProcAddress = @ptrCast(std.c.dlsym(self.handle, "vkGetInstanceProcAddr"));

        if (self.getInstanceProcAddress != null) {
            self.available = true;
        }
    }

    fn deinit(self: *Self) void {
        self.available = false;
        self.getInstanceProcAddress = null;

        _ = std.c.dlclose(self.handle.?);

        self.handle = null;
    }
};
var vk_loader: VulkanLoaderState = .{};

fn getInstanceProcAddress(instance: vk.Instance, procname: [*:0]const u8) vk.PfnVoidFunction {
    if (!vk_loader.available) {
        vk_loader.init();

        if (!vk_loader.available) {
            return null;
        }
    }

    const procname_slice: []const u8 = std.mem.span(procname);

    if (std.mem.eql(u8, procname_slice, "vkGetInstanceProcAddr")) {
        return @ptrCast(vk_loader.getInstanceProcAddress);
    }

    const proc: vk.PfnVoidFunction = @ptrCast(vk_loader.getInstanceProcAddress.?(instance, procname));
    return proc orelse @ptrCast(std.c.dlsym(vk_loader.handle, procname));
}
