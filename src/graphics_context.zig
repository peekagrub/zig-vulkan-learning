const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const glfw = @import("glfw");

const Allocator = std.mem.Allocator;

const BaseWrapper = vk.BaseWrapper;
const InstanceWrapper = vk.InstanceWrapper;
const DeviceWrapper = vk.DeviceWrapper;

const Instance = vk.InstanceProxy;
const Device = vk.DeviceProxy;

const use_validation: bool = builtin.mode == .Debug or builtin.mode == .ReleaseSafe;

const width: c_int = 800;
const height: c_int = 600;

const required_validation_layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};
const required_device_extensions = [_][*:0]const u8{vk.extensions.khr_swapchain.name};

pub const GraphicsContext = struct {
    allocator: Allocator,

    window: *glfw.Window,
    vkb: BaseWrapper,

    instance: Instance,
    debug_messenger: vk.DebugUtilsMessengerEXT,
    surface: vk.SurfaceKHR,
    pdev: vk.PhysicalDevice,
    props: vk.PhysicalDeviceProperties,

    dev: Device,
    graphics_queue: Queue,
    transfer_queue: Queue,
    present_queue: Queue,

    pub fn init(allocator: Allocator) !GraphicsContext {
        var self: GraphicsContext = undefined;
        self.allocator = allocator;

        try self.init_window();
        errdefer self.deinit_window();

        try self.init_vulkan();
        errdefer self.deinit_vulkan();

        return self;
    }

    pub fn deinit(self: GraphicsContext) void {
        self.deinit_vulkan();
        self.deinit_window();
    }

    pub fn allocate(self: *const GraphicsContext, requirements: vk.MemoryRequirements, flags: vk.MemoryPropertyFlags) !vk.DeviceMemory {
        return try self.dev.allocateMemory(&vk.MemoryAllocateInfo{
            .allocation_size = requirements.size,
            .memory_type_index = try self.find_memory_type_index(requirements.memory_type_bits, flags),
        }, null);
    }

    pub fn get_device_name(self: *const GraphicsContext) []const u8 {
        return std.mem.sliceTo(&self.props.device_name, 0);
    }

    pub fn get_window_size(self: GraphicsContext) vk.Extent2D {
        const framebuf_size = self.window.getFramebufferSize();

        return .{
            .width = @intCast(framebuf_size[0]),
            .height = @intCast(framebuf_size[1]),
        };
    }

    pub fn wait_on_present_queue(self: GraphicsContext) !void {
        try self.dev.queueWaitIdle(self.present_queue.handle);
    }

    fn find_memory_type_index(self: *const GraphicsContext, memory_type_bits: u32, flags: vk.MemoryPropertyFlags) !u32 {
        const mem_props = self.instance.getPhysicalDeviceMemoryProperties(self.pdev);

        for (mem_props.memory_types[0..mem_props.memory_type_count], 0..) |mem_type, i| {
            if (memory_type_bits & @as(u32, 1) << @truncate(i) != 0 and mem_type.property_flags.contains(flags)) {
                return @truncate(i);
            }
        }

        return error.NoSuitableMemoryType;
    }

    fn init_window(self: *GraphicsContext) !void {
        try glfw.init();

        if (!glfw.isVulkanSupported()) {
            std.log.err("GLFW could not find vulkan\n", .{});
            return error.NoVulkan;
        }

        glfw.windowHint(.client_api, .no_api);

        self.window = try glfw.Window.create(width, height, "Vulkan", null, null);
    }

    fn init_vulkan(self: *GraphicsContext) !void {
        self.vkb = BaseWrapper.load(glfw.getInstanceProcAddress);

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

        if (use_validation) {
            if (!try check_validation_layers(&self.vkb, self.allocator)) {
                return error.LayerNotPresent;
            }
        }

        var extension_names = try get_required_extensions(self.allocator);
        defer extension_names.deinit(self.allocator);

        const app_info = vk.ApplicationInfo{
            .p_application_name = "Hello Triangle",
            .application_version = @bitCast(vk.makeApiVersion(0, 0, 0, 0)),
            .p_engine_name = "No Engine",
            .engine_version = @bitCast(vk.makeApiVersion(0, 0, 0, 0)),
            .api_version = @bitCast(vk.API_VERSION_1_2),
        };

        const create_info = vk.InstanceCreateInfo{
            .p_next = if (use_validation) &debug_create_info else null,
            .flags = .{ .enumerate_portability_bit_khr = true },
            .p_application_info = &app_info,
            .enabled_extension_count = @intCast(extension_names.items.len),
            .pp_enabled_extension_names = extension_names.items.ptr,
            .enabled_layer_count = if (use_validation) required_validation_layers.len else 0,
            .pp_enabled_layer_names = if (use_validation) @ptrCast(&required_validation_layers) else null,
        };

        const instance = try self.vkb.createInstance(&create_info, null);

        const vki = try self.allocator.create(InstanceWrapper);
        errdefer self.allocator.destroy(vki);
        vki.* = InstanceWrapper.load(instance, self.vkb.dispatch.vkGetInstanceProcAddr.?);
        self.instance = Instance.init(instance, vki);
        errdefer self.instance.destroyInstance(null);

        if (use_validation) {
            self.debug_messenger = try self.instance.createDebugUtilsMessengerEXT(&debug_create_info, null);
        }

        try glfw.createWindowSurface(self.instance.handle, self.window, null, &self.surface);
        errdefer self.instance.destroySurfaceKHR(self.surface, null);

        const candidate = try pick_physical_device(self.instance, self.surface, self.allocator);
        self.pdev = candidate.pdev;
        self.props = candidate.props;

        const dev = try init_device(self.instance, candidate, self.allocator);

        const vkd = try self.allocator.create(DeviceWrapper);
        errdefer self.allocator.destroy(vkd);

        vkd.* = DeviceWrapper.load(dev, self.instance.wrapper.dispatch.vkGetDeviceProcAddr.?);
        self.dev = Device.init(dev, vkd);
        errdefer self.dev.destroyDevice(null);

        self.graphics_queue = Queue.init(self.dev, candidate.queues.graphics_family);
        self.transfer_queue = Queue.init(self.dev, candidate.queues.transfer_family);
        self.present_queue = Queue.init(self.dev, candidate.queues.present_family);
    }

    fn deinit_window(self: GraphicsContext) void {
        self.window.destroy();
        glfw.terminate();
    }

    fn deinit_vulkan(self: GraphicsContext) void {
        self.dev.destroyDevice(null);
        if (use_validation) {
            self.instance.destroyDebugUtilsMessengerEXT(self.debug_messenger, null);
        }
        self.instance.destroySurfaceKHR(self.surface, null);
        self.instance.destroyInstance(null);

        self.allocator.destroy(self.dev.wrapper);
        self.allocator.destroy(self.instance.wrapper);
    }
};

const Queue = struct {
    handle: vk.Queue,
    family: u32,

    fn init(device: Device, family: u32) Queue {
        return .{
            .handle = device.getDeviceQueue(family, 0),
            .family = family,
        };
    }
};

fn get_required_extensions(allocator: Allocator) !std.ArrayList([*:0]const u8) {
    var extension_names: std.ArrayList([*:0]const u8) = .empty;

    if (use_validation) {
        try extension_names.append(allocator, vk.extensions.ext_debug_utils.name);
    }

    try extension_names.append(allocator, vk.extensions.khr_portability_enumeration.name);
    try extension_names.append(allocator, vk.extensions.khr_get_physical_device_properties_2.name);

    const glfw_exts = try glfw.getRequiredInstanceExtensions();
    try extension_names.appendSlice(allocator, glfw_exts);

    return extension_names;
}

fn check_validation_layers(vkb: *const BaseWrapper, allocator: Allocator) !bool {
    const available_layers = try vkb.enumerateInstanceLayerPropertiesAlloc(allocator);
    defer allocator.free(available_layers);

    for (required_validation_layers) |required_layer| {
        for (available_layers) |layer| {
            if (std.mem.eql(u8, std.mem.span(required_layer), std.mem.sliceTo(&layer.layer_name, 0))) {
                break;
            }
        } else {
            return false;
        }
    }
    return true;
}

const DeviceCandidate = struct {
    pdev: vk.PhysicalDevice,
    props: vk.PhysicalDeviceProperties,
    queues: QueueAllocation,
};

const QueueAllocation = struct {
    graphics_family: u32,
    transfer_family: u32,
    present_family: u32,
};

fn init_device(instance: Instance, candidate: DeviceCandidate, allocator: Allocator) !vk.Device {
    const priority = [_]f32{1.0};

    var queue_create_info: std.AutoArrayHashMap(vk.DeviceQueueCreateInfo, void) = .init(allocator);
    defer queue_create_info.deinit();
    try queue_create_info.ensureTotalCapacity(3);

    queue_create_info.putAssumeCapacity(.{
        .s_type = .device_queue_create_info,
        .queue_family_index = candidate.queues.graphics_family,
        .queue_count = 1,
        .p_queue_priorities = &priority,
    }, {});
    queue_create_info.putAssumeCapacity(.{
        .s_type = .device_queue_create_info,
        .queue_family_index = candidate.queues.transfer_family,
        .queue_count = 1,
        .p_queue_priorities = &priority,
    }, {});
    queue_create_info.putAssumeCapacity(.{
        .s_type = .device_queue_create_info,
        .queue_family_index = candidate.queues.present_family,
        .queue_count = 1,
        .p_queue_priorities = &priority,
    }, {});

    const keys = queue_create_info.keys();

    const device_features = vk.PhysicalDeviceFeatures{};

    const create_info = vk.DeviceCreateInfo{
        .p_queue_create_infos = @ptrCast(keys),
        .queue_create_info_count = @intCast(keys.len),
        .p_enabled_features = &device_features,
        .enabled_layer_count = if (use_validation) required_validation_layers.len else 0,
        .pp_enabled_layer_names = if (use_validation) @ptrCast(&required_validation_layers) else null,
        .enabled_extension_count = required_device_extensions.len,
        .pp_enabled_extension_names = @ptrCast(&required_device_extensions),
    };

    return try instance.createDevice(candidate.pdev, &create_info, null);
}

fn pick_physical_device(instance: Instance, surface: vk.SurfaceKHR, allocator: Allocator) !DeviceCandidate {
    const pdevs = try instance.enumeratePhysicalDevicesAlloc(allocator);
    defer allocator.free(pdevs);

    for (pdevs) |pdev| {
        if (try is_device_suitable(instance, pdev, surface, allocator)) |canidate| {
            return canidate;
        }
    }

    return error.NoSuitableDevice;
}

fn is_device_suitable(instance: Instance, pdev: vk.PhysicalDevice, surface: vk.SurfaceKHR, allocator: Allocator) !?DeviceCandidate {
    const props = instance.getPhysicalDeviceProperties(pdev);

    if (!try check_device_extension_support(instance, pdev, allocator)) {
        return null;
    }

    if (!try check_surface_support(instance, pdev, surface)) {
        return null;
    }

    if (try find_queue_families(instance, pdev, surface, allocator)) |allocation| {
        return DeviceCandidate{
            .pdev = pdev,
            .props = props,
            .queues = allocation,
        };
    }

    return null;
}

fn check_device_extension_support(instance: Instance, pdev: vk.PhysicalDevice, allocator: Allocator) !bool {
    const available_extensions = try instance.enumerateDeviceExtensionPropertiesAlloc(pdev, null, allocator);
    defer allocator.free(available_extensions);

    for (required_device_extensions) |req_extension| {
        var extension_found = false;

        for (available_extensions) |extension| {
            const extension_name = std.mem.sliceTo(&extension.extension_name, 0);

            extension_found = std.mem.eql(u8, std.mem.span(req_extension), extension_name);
            if (extension_found) {
                break;
            }
        }

        if (!extension_found) {
            return false;
        }
    }

    return true;
}

fn check_surface_support(instance: Instance, pdev: vk.PhysicalDevice, surface: vk.SurfaceKHR) !bool {
    var format_count: u32 = undefined;
    _ = try instance.getPhysicalDeviceSurfaceFormatsKHR(pdev, surface, &format_count, null);

    var present_mode_count: u32 = undefined;
    _ = try instance.getPhysicalDeviceSurfacePresentModesKHR(pdev, surface, &present_mode_count, null);

    return format_count > 0 and present_mode_count > 0;
}

fn find_queue_families(instance: Instance, pdev: vk.PhysicalDevice, surface: vk.SurfaceKHR, allocator: Allocator) !?QueueAllocation {
    const families = try instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(pdev, allocator);
    defer allocator.free(families);

    var graphics_family: ?u32 = null;
    var transfer_family: ?u32 = null;
    var present_family: ?u32 = null;

    for (families, 0..) |properties, i| {
        const family: u32 = @intCast(i);

        if (graphics_family == null and properties.queue_flags.graphics_bit) {
            graphics_family = family;
        } else if (transfer_family == null and (properties.queue_flags.transfer_bit or properties.queue_flags.compute_bit or properties.queue_flags.graphics_bit)) {
            transfer_family = family;
        }

        if (present_family == null and try instance.getPhysicalDeviceSurfaceSupportKHR(pdev, family, surface) == .true) {
            present_family = family;
        }
    }

    if (graphics_family != null and present_family != null) {
        return QueueAllocation{
            .graphics_family = graphics_family.?,
            .transfer_family = if (transfer_family) |trans| trans else graphics_family.?,
            .present_family = present_family.?,
        };
    }

    return null;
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
        std.log.debug("[{s}] Message:\n{s}\n", .{ type_str, message });
    } else if (severity.warning_bit_ext) {
        std.log.warn("[{s}] Message:\n{s}\n", .{ type_str, message });
    } else if (severity.error_bit_ext) {
        std.log.err("[{s}] Message:\n{s}\n", .{ type_str, message });
    } else {
        std.log.info("[{s}] Message:\n{s}\n", .{ type_str, message });
    }

    return .false;
}
