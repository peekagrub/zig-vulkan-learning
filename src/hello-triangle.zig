const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");

const Allocator = std.mem.Allocator;

const BaseWrapper = vk.BaseWrapper;
const InstanceWrapper = vk.InstanceWrapper;

const Instance = vk.InstanceProxy;

const WIDTH: c_int = 800;
const HEIGHT: c_int = 600;

pub const TriangleApp = struct {
    const Self = @This();

    allocator: Allocator,

    window: *glfw.Window,
    vkb: BaseWrapper,
    vki: *InstanceWrapper,

    instance: Instance,

    pub fn init(allocator: Allocator) !Self {
        var self: Self = undefined;
        self.allocator = allocator;

        try self.init_window();
        errdefer self.deinit_window();

        try self.init_vulkan();

        return self;
    }

    pub fn deinit(self: *Self) void {
        self.deinit_vulkan();
        self.deinit_window();
    }

    pub fn run(self: *Self) !void {
        while (!self.window.shouldClose()) {
            glfw.pollEvents();
        }
    }

    fn init_window(self: *Self) !void {
        try glfw.init();
        glfw.windowHint(.client_api, .no_api);
        glfw.windowHint(.resizable, false);

        self.window = try glfw.Window.create(WIDTH, HEIGHT, "Vulkan", null, null);
    }

    fn init_vulkan(self: *Self) !void {
        self.vkb = BaseWrapper.load(glfw.getInstanceProcAddress);

        var extension_names: std.ArrayList([*:0]const u8) = .empty;
        defer extension_names.deinit(self.allocator);
        try extension_names.append(self.allocator, vk.extensions.ext_debug_utils.name);
        try extension_names.append(self.allocator, vk.extensions.khr_portability_enumeration.name);
        try extension_names.append(self.allocator, vk.extensions.khr_get_physical_device_properties_2.name);

        const glfw_exts = try glfw.getRequiredInstanceExtensions();
        try extension_names.appendSlice(self.allocator, glfw_exts);

        const app_info = vk.ApplicationInfo{
            .p_application_name = "Hello Triangle",
            .application_version = @bitCast(vk.makeApiVersion(0, 1, 0, 0)),
            .p_engine_name = "No Engine",
            .engine_version = @bitCast(vk.makeApiVersion(0, 1, 0, 0)),
            .api_version = @bitCast(vk.API_VERSION_1_0),
        };

        const create_info = vk.InstanceCreateInfo{
            .p_application_info = &app_info,
            .enabled_extension_count = @intCast(extension_names.items.len),
            .pp_enabled_extension_names = extension_names.items.ptr,
            .enabled_layer_count = 0,
            .flags = .{ .enumerate_portability_bit_khr = true },
        };

        const instance = try self.vkb.createInstance(&create_info, null);

        self.vki = try self.allocator.create(InstanceWrapper);
        errdefer self.allocator.destroy(self.vki);
        self.vki.* = InstanceWrapper.load(instance, self.vkb.dispatch.vkGetInstanceProcAddr.?);
        self.instance = Instance.init(instance, self.vki);
        errdefer self.instance.destroyInstance(null);
    }

    fn deinit_window(self: *Self) void {
        self.window.destroy();
        glfw.terminate();
    }

    fn deinit_vulkan(self: *Self) void {
        self.instance.destroyInstance(null);
        self.allocator.destroy(self.vki);
    }
};
