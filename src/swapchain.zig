const std = @import("std");
const vk = @import("vulkan");
const GraphicsContext = @import("graphics_context.zig").GraphicsContext;

const Allocator = std.mem.Allocator;

pub const Swapchain = struct {
    const Self = @This();

    gc: *const GraphicsContext,
    allocator: Allocator,

    handle: vk.SwapchainKHR,

    surface_format: vk.SurfaceFormatKHR,
    present_mode: vk.PresentModeKHR,
    extent: vk.Extent2D,

    swap_chain_image: []vk.Image,

    pub fn init(gc: *const GraphicsContext, allocator: Allocator, extent: vk.Extent2D) !Self {
        return try init_recycle(gc, allocator, extent, .null_handle);
    }

    pub fn init_recycle(gc: *const GraphicsContext, allocator: Allocator, extent: vk.Extent2D, old_handle: vk.SwapchainKHR) !Self {
        const caps = try gc.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(gc.pdev, gc.surface);
        const actual_extent = find_actual_extent(caps, extent);

        const format = try find_surface_format(gc, allocator);
        const present_mode = try find_present_mode(gc, allocator);

        const image_count = blk: {
            if (caps.max_image_count > 0 and caps.min_image_count + 1 > caps.max_image_count) {
                break :blk caps.max_image_count;
            } else {
                break :blk caps.min_image_count + 1;
            }
        };

        const qfi = [_]u32{ gc.graphics_queue.family, gc.present_queue.family };
        const sharing_mode: vk.SharingMode = if (gc.graphics_queue.family != gc.present_queue.family)
            .concurrent
        else
            .exclusive;

        const create_info = vk.SwapchainCreateInfoKHR{
            .surface = gc.surface,
            .min_image_count = image_count,
            .image_format = format.format,
            .image_color_space = format.color_space,
            .image_extent = actual_extent,
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment_bit = true },
            .image_sharing_mode = sharing_mode,
            .queue_family_index_count = qfi.len,
            .p_queue_family_indices = &qfi,
            .pre_transform = caps.current_transform,
            .composite_alpha = .{ .opaque_bit_khr = true },
            .present_mode = present_mode,
            .clipped = .true,
            .old_swapchain = old_handle,
        };

        const handle = try gc.dev.createSwapchainKHR(&create_info, null);
        errdefer gc.dev.destroySwapchainKHR(handle, null);

        if (old_handle != .null_handle) {
            gc.dev.destroySwapchainKHR(old_handle, null);
        }

        const images = try gc.dev.getSwapchainImagesAllocKHR(handle, allocator);

        return Self{
            .gc = gc,
            .allocator = allocator,
            .handle = handle,
            .surface_format = format,
            .present_mode = present_mode,
            .extent = actual_extent,
            .swap_chain_image = images,
        };
    }

    pub fn deinit(self: Self) void {
        self.allocator.free(self.swap_chain_image);
        self.gc.dev.destroySwapchainKHR(self.handle, null);
    }
};

fn find_actual_extent(caps: vk.SurfaceCapabilitiesKHR, extent: vk.Extent2D) vk.Extent2D {
    if (caps.current_extent.width != 0xffff_ffff) {
        return caps.current_extent;
    } else {
        return .{
            .width = std.math.clamp(extent.width, caps.min_image_extent.width, caps.max_image_extent.width),
            .height = std.math.clamp(extent.height, caps.min_image_extent.height, caps.max_image_extent.height),
        };
    }
}

fn find_surface_format(gc: *const GraphicsContext, allocator: Allocator) !vk.SurfaceFormatKHR {
    const preferred = vk.SurfaceFormatKHR{
        .format = .b8g8r8a8_srgb,
        .color_space = .srgb_nonlinear_khr,
    };

    const surface_formats = try gc.instance.getPhysicalDeviceSurfaceFormatsAllocKHR(gc.pdev, gc.surface, allocator);
    defer allocator.free(surface_formats);

    for (surface_formats) |format| {
        if (std.meta.eql(preferred, format)) {
            return preferred;
        }
    }

    return surface_formats[0];
}

fn find_present_mode(gc: *const GraphicsContext, allocator: Allocator) !vk.PresentModeKHR {
    const preferred = [_]vk.PresentModeKHR{
        .mailbox_khr,
        .immediate_khr,
    };

    const present_modes = try gc.instance.getPhysicalDeviceSurfacePresentModesAllocKHR(gc.pdev, gc.surface, allocator);
    defer allocator.free(present_modes);

    for (preferred) |mode| {
        if (std.mem.indexOfScalar(vk.PresentModeKHR, present_modes, mode) != null) {
            return mode;
        }
    }

    return .fifo_khr;
}
