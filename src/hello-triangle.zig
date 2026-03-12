const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");
const build = @import("builtin");

const Allocator = std.mem.Allocator;

const BaseWrapper = vk.BaseWrapper;
const InstanceWrapper = vk.InstanceWrapper;

const Instance = vk.InstanceProxy;

const WIDTH: c_int = 800;
const HEIGHT: c_int = 600;

const required_validation_layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};

pub const TriangleApp = struct {
    const Self = @This();

    allocator: Allocator,

    window: *glfw.Window,
    vkb: BaseWrapper,
    vki: *InstanceWrapper,

    instance: Instance,
    debug_messenger: vk.DebugUtilsMessengerEXT,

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
        try self.create_vulkan_instance();
    }

    fn create_vulkan_instance(self: *Self) !void {
        self.vkb = BaseWrapper.load(glfw.getInstanceProcAddress);

        var enabled_layer_count: u32 = 0;
        var enabled_layer_names: ?[*]const [*:0]const u8 = null;
        var p_next: ?*const anyopaque = null;

        const debug_create_info = vk.DebugUtilsMessengerCreateInfoEXT{
            .message_severity = .{
                .verbose_bit_ext = true,
                .info_bit_ext = false,
                .warning_bit_ext = true,
                .error_bit_ext = true,
            },
            .message_type = .{
                .general_bit_ext = true,
                .validation_bit_ext = true,
                .performance_bit_ext = true,
            },
            .pfn_user_callback = &debug_utils_messenger_callback,
            .p_user_data = null,
        };

        if (build.mode == .Debug) {
            if (!try self.check_validation_layers()) {
                return error.LayerNotPresent;
            }

            enabled_layer_count = required_validation_layers.len;
            enabled_layer_names = @ptrCast(&required_validation_layers);
            p_next = &debug_create_info;
        }

        var extension_names = try self.get_required_extensions();
        defer extension_names.deinit(self.allocator);

        const app_info = vk.ApplicationInfo{
            .p_application_name = "Hello Triangle",
            .application_version = @bitCast(vk.makeApiVersion(0, 1, 0, 0)),
            .p_engine_name = "No Engine",
            .engine_version = @bitCast(vk.makeApiVersion(0, 1, 0, 0)),
            .api_version = @bitCast(vk.API_VERSION_1_0),
        };

        const create_info = vk.InstanceCreateInfo{
            .p_next = p_next,
            .flags = .{ .enumerate_portability_bit_khr = true },
            .p_application_info = &app_info,
            .enabled_extension_count = @intCast(extension_names.items.len),
            .pp_enabled_extension_names = extension_names.items.ptr,
            .enabled_layer_count = enabled_layer_count,
            .pp_enabled_layer_names = enabled_layer_names,
        };

        const instance = try self.vkb.createInstance(&create_info, null);

        self.vki = try self.allocator.create(InstanceWrapper);
        errdefer self.allocator.destroy(self.vki);
        self.vki.* = InstanceWrapper.load(instance, self.vkb.dispatch.vkGetInstanceProcAddr.?);
        self.instance = Instance.init(instance, self.vki);
        errdefer self.instance.destroyInstance(null);

        if (build.mode == .Debug) {
            self.debug_messenger = try self.instance.createDebugUtilsMessengerEXT(&debug_create_info, null);
        }
    }

    fn get_required_extensions(self: *const Self) !std.ArrayList([*:0]const u8) {
        var extension_names: std.ArrayList([*:0]const u8) = .empty;

        if (build.mode == .Debug) {
            try extension_names.append(self.allocator, vk.extensions.ext_debug_utils.name);
        }

        try extension_names.append(self.allocator, vk.extensions.khr_portability_enumeration.name);
        try extension_names.append(self.allocator, vk.extensions.khr_get_physical_device_properties_2.name);

        const glfw_exts = try glfw.getRequiredInstanceExtensions();
        try extension_names.appendSlice(self.allocator, glfw_exts);

        return extension_names;
    }

    fn check_validation_layers(self: *const Self) !bool {
        const available_layers = try self.vkb.enumerateInstanceLayerPropertiesAlloc(self.allocator);
        defer self.allocator.free(available_layers);

        for (required_validation_layers) |req_layer| {
            var layer_found = false;

            for (available_layers) |layer| {
                const layer_name = std.mem.sliceTo(&layer.layer_name, 0);

                layer_found = std.mem.eql(u8, std.mem.span(req_layer), layer_name);
                if (layer_found) {
                    break;
                }
            }

            if (!layer_found) {
                return false;
            }
        }

        return true;
    }

    fn deinit_window(self: *const Self) void {
        self.window.destroy();
        glfw.terminate();
    }

    fn deinit_vulkan(self: *const Self) void {
        if (build.mode == .Debug) {
            self.instance.destroyDebugUtilsMessengerEXT(self.debug_messenger, null);
        }
        self.instance.destroyInstance(null);
        self.allocator.destroy(self.vki);
    }

    fn debug_utils_messenger_callback(
        severity: vk.DebugUtilsMessageSeverityFlagsEXT,
        msg_type: vk.DebugUtilsMessageTypeFlagsEXT,
        callback_data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
        _: ?*anyopaque,
    ) callconv(.c) vk.Bool32 {
        const type_str = if (msg_type.general_bit_ext) "general" else if (msg_type.validation_bit_ext) "validation" else if (msg_type.performance_bit_ext) "performance" else if (msg_type.device_address_binding_bit_ext) "device addr" else "unknown";
        const message: [*c]const u8 = if (callback_data) |cb_data| cb_data.p_message else "NO MESSAGE";

        if (severity.verbose_bit_ext) {
            std.log.debug("[{s}]. Message:\n\t{s}\n", .{ type_str, message });
        } else if (severity.warning_bit_ext) {
            std.log.warn("[{s}]. Message:\n\t{s}\n", .{ type_str, message });
        } else if (severity.error_bit_ext) {
            std.log.err("[{s}]. Message:\n\t{s}\n", .{ type_str, message });
        } else {
            std.log.info("[{s}]. Message:\n\t{s}\n", .{ type_str, message });
        }

        return .false;
    }
};
