const std = @import("std");
const vk = @import("vulkan");

const QueueAllocation = @import("graphics_context.zig").GraphicsContext.QueueAllocation;

const log = std.log.scoped(.swapchain);

const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

pub const Swapchain = struct {
    const Self = @This();

    gpa: Allocator,
    heap: *ArenaAllocator,

    instance: vk.InstanceProxy,
    device: vk.DeviceProxy,
    physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR = .null,

    queue_families: []u32,

    surface_format: vk.SurfaceFormatKHR = undefined,
    surface_present_mode: vk.PresentModeKHR = undefined,

    handle: vk.SwapchainKHR = .null,
    images: []vk.Image = undefined,
    image_views: []vk.ImageView = undefined,

    pub fn init(
        instance: vk.InstanceProxy,
        device: vk.DeviceProxy,
        physical_device: vk.PhysicalDevice,
        surface: vk.SurfaceKHR,
        window_dims: struct { u32, u32 },
        queue_allocation: QueueAllocation,
        gpa: Allocator,
        temp: Allocator,
    ) !Self {
        const heap = try gpa.create(ArenaAllocator);
        errdefer gpa.destroy(heap);

        const width, const height = window_dims;
        const window_extent = vk.Extent2D{
            .width = width,
            .height = height,
        };

        heap.* = .init(temp);
        errdefer heap.deinit();

        const queue_families = try queue_allocation.getSwapchainFamilies(gpa);
        errdefer gpa.free(queue_families);

        var self = Self{
            .gpa = gpa,
            .heap = heap,
            .instance = instance,
            .device = device,
            .physical_device = physical_device,
            .surface = surface,
            .queue_families = queue_families,
        };

        self.surface_format = try findSurfaceFormat(
            instance,
            physical_device,
            surface,
            heap.allocator(),
        );
        _ = heap.reset(.retain_capacity);

        self.surface_present_mode = try findSurfacePresentMode(
            instance,
            physical_device,
            surface,
            heap.allocator(),
        );
        _ = heap.reset(.retain_capacity);

        try self.initRecycle(window_extent);
        errdefer {
            self.deinitImages();
            self.device.destroySwapchainKHR(self.handle, null);
        }

        return self;
    }

    fn initRecycle(self: *Self, window_extent: vk.Extent2D) !void {
        var capabilities: vk.SurfaceCapabilities2KHR = .{ .surface_capabilities = undefined };
        try self.instance.getPhysicalDeviceSurfaceCapabilities2KHR(
            self.physical_device,
            &vk.PhysicalDeviceSurfaceInfo2KHR{ .surface = self.surface },
            &capabilities,
        );

        const surface_extent = getSurfaceExtent(capabilities.surface_capabilities, window_extent);

        const image_count =
            if (capabilities.surface_capabilities.max_image_count > 0) @min(
                capabilities.surface_capabilities.min_image_count + 1,
                capabilities.surface_capabilities.max_image_count,
            ) else capabilities.surface_capabilities.min_image_count + 1;

        self.handle = try self.device.createSwapchainKHR(&vk.SwapchainCreateInfoKHR{
            .surface = self.surface,
            .min_image_count = image_count,
            .image_format = self.surface_format.format,
            .image_color_space = self.surface_format.color_space,
            .image_extent = surface_extent,
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = if (self.queue_families.len > 1) .concurrent else .exclusive,
            .queue_family_index_count = @intCast(self.queue_families.len),
            .p_queue_family_indices = self.queue_families.ptr,
            .pre_transform = capabilities.surface_capabilities.current_transform,
            .composite_alpha = .{ .opaque_khr = true },
            .present_mode = self.surface_present_mode,
            .clipped = .true,
            .old_swapchain = self.handle,
        }, null);
        errdefer self.device.destroySwapchainKHR(self.handle, null);

        try self.createSwapchainImages();
        errdefer self.deinitImages();
    }

    pub fn recreate(self: *Self, window_extent: vk.Extent2D) !void {
        const old_handle = self.handle;
        defer self.device.destroySwapchainKHR(old_handle, null);

        self.deinitImages();

        self.initRecycle(window_extent);
    }

    fn deinitImages(self: *Self) void {
        for (self.image_views) |image_view| {
            self.device.destroyImageView(image_view, null);
        }
        _ = self.heap.reset(.retain_capacity);
    }

    pub fn deinit(self: *Self) void {
        self.deinitImages();
        self.heap.deinit();
        self.gpa.destroy(self.heap);

        self.gpa.free(self.queue_families);
        self.device.destroySwapchainKHR(self.handle, null);
    }

    fn createSwapchainImages(self: *Self) !void {
        const allocator = self.heap.allocator();
        errdefer _ = self.heap.reset(.free_all);

        self.images = try self.device.getSwapchainImagesAllocKHR(self.handle, allocator);
        self.image_views = try allocator.alloc(vk.ImageView, self.images.len);

        var i: usize = 0;
        errdefer {
            for (self.image_views[0..i]) |image_view| {
                self.device.destroyImageView(image_view, null);
            }
        }

        for (self.images) |image| {
            self.image_views[i] = try self.device.createImageView(&vk.ImageViewCreateInfo{
                .image = image,
                .view_type = .@"2d",
                .format = self.surface_format.format,
                .components = .{
                    .r = .identity,
                    .g = .identity,
                    .b = .identity,
                    .a = .identity,
                },
                .subresource_range = .{
                    .aspect_mask = .{ .color = true },
                    .base_mip_level = 0,
                    .level_count = 1,
                    .base_array_layer = 0,
                    .layer_count = 1,
                },
            }, null);

            i += 1;
        }
    }
};

pub fn findSurfaceFormat(
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    allocator: Allocator,
) !vk.SurfaceFormatKHR {
    const preferred_formats = vk.SurfaceFormatKHR{
        .format = .b8g8r8_srgb,
        .color_space = .srgb_nonlinear_khr,
    };

    const surface_info: vk.PhysicalDeviceSurfaceInfo2KHR = .{
        .surface = surface,
    };
    var formats = try allocator.alloc(vk.SurfaceFormat2KHR, 0);
    var count: u32 = 0;
    var result = vk.Result.incomplete;
    while (result == .incomplete) {
        _ = try instance.getPhysicalDeviceSurfaceFormats2KHR(
            physical_device,
            &surface_info,
            &count,
            null,
        );
        formats = try allocator.realloc(formats, count);
        @memset(formats, vk.SurfaceFormat2KHR{ .surface_format = undefined });
        result = try instance.getPhysicalDeviceSurfaceFormats2KHR(
            physical_device,
            &surface_info,
            &count,
            formats.ptr,
        );
    }

    for (formats) |format| {
        if (format.surface_format.format == preferred_formats.format and
            format.surface_format.color_space == preferred_formats.color_space)
        {
            return format.surface_format;
        }
    } else {
        return formats[0].surface_format;
    }
}

pub fn findSurfacePresentMode(
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    allocator: Allocator,
) !vk.PresentModeKHR {
    const present_modes = try instance.getPhysicalDeviceSurfacePresentModesAllocKHR(
        physical_device,
        surface,
        allocator,
    );

    for (present_modes) |mode| {
        if (mode == .mailbox_khr) {
            return .mailbox_khr;
        }
    } else {
        return .fifo_khr;
    }
}

fn getSurfaceExtent(capabilities: vk.SurfaceCapabilitiesKHR, window_extent: vk.Extent2D) vk.Extent2D {
    if (capabilities.current_extent.width == 0xffff_ffff and
        capabilities.current_extent.width == 0xffff_ffff)
    {
        return window_extent;
    } else {
        return vk.Extent2D{
            .width = std.math.clamp(
                window_extent.width,
                capabilities.min_image_extent.width,
                capabilities.max_image_extent.width,
            ),
            .height = std.math.clamp(
                window_extent.height,
                capabilities.min_image_extent.height,
                capabilities.max_image_extent.height,
            ),
        };
    }
}
