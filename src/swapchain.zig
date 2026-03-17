const std = @import("std");
const vk = @import("vulkan");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Pipeline = @import("pipeline.zig").Pipeline;
const Buffers = @import("buffers.zig").Buffers;

const Allocator = std.mem.Allocator;

pub const frames_in_flight = 2;

pub const Swapchain = struct {
    pub const PresentState = enum {
        optimal,
        suboptimal,
    };

    allocator: Allocator,

    surface_format: vk.SurfaceFormatKHR,
    present_mode: vk.PresentModeKHR,
    extent: vk.Extent2D,
    handle: vk.SwapchainKHR,

    swap_images: []SwapImage,
    frame_index: usize,

    acquire_semaphores: []vk.Semaphore,
    frame_fences: []vk.Fence,

    pub fn init(gc: *const GraphicsContext, allocator: Allocator, extent: vk.Extent2D) !Swapchain {
        return try init_recycle(gc, allocator, extent, .null_handle);
    }

    pub fn init_recycle(gc: *const GraphicsContext, allocator: Allocator, extent: vk.Extent2D, old_handle: vk.SwapchainKHR) !Swapchain {
        const caps = try gc.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(gc.pdev, gc.surface);
        const actual_extent = find_actual_extent(caps, extent);
        if (actual_extent.width == 0 or actual_extent.height == 0) {
            return error.InvalidSurfaceDimensions;
        }

        const surface_format = try find_surface_format(gc, allocator);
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

        const handle = gc.dev.createSwapchainKHR(&.{
            .surface = gc.surface,
            .min_image_count = image_count,
            .image_format = surface_format.format,
            .image_color_space = surface_format.color_space,
            .image_extent = actual_extent,
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment_bit = true, .transfer_dst_bit = true },
            .image_sharing_mode = sharing_mode,
            .queue_family_index_count = qfi.len,
            .p_queue_family_indices = &qfi,
            .pre_transform = caps.current_transform,
            .composite_alpha = .{ .opaque_bit_khr = true },
            .present_mode = present_mode,
            .clipped = .true,
            .old_swapchain = old_handle,
        }, null) catch {
            return error.SwachainCreationFailed;
        };
        errdefer gc.dev.destroySwapchainKHR(handle, null);

        if (old_handle != .null_handle) {
            gc.dev.destroySwapchainKHR(old_handle, null);
        }

        const swap_images = try init_swapchain_images(gc, handle, surface_format.format, allocator);
        errdefer {
            for (swap_images) |si| si.deinit(gc);
            allocator.free(swap_images);
        }

        const acquire_semaphores = try init_semaphores(frames_in_flight, gc, allocator);
        errdefer {
            for (acquire_semaphores) |sema| gc.dev.destroySemaphore(sema, null);
            allocator.free(acquire_semaphores);
        }

        const frame_fences = try init_fences(frames_in_flight, gc, allocator);
        errdefer {
            for (frame_fences) |fence| gc.dev.destroyFence(fence, null);
            allocator.free(frame_fences);
        }

        return Swapchain{
            .allocator = allocator,
            .surface_format = surface_format,
            .present_mode = present_mode,
            .extent = actual_extent,
            .handle = handle,
            .swap_images = swap_images,
            .frame_index = 0,
            .acquire_semaphores = acquire_semaphores,
            .frame_fences = frame_fences,
        };
    }

    fn wait_for_fences(self: Swapchain, gc: *const GraphicsContext) !void {
        _ = try gc.dev.waitForFences(@intCast(self.frame_fences.len), self.frame_fences.ptr, .true, std.math.maxInt(u64));
    }

    fn deinit_except_swapchain(self: Swapchain, gc: *const GraphicsContext) void {
        self.wait_for_fences(gc) catch return;
        for (self.frame_fences) |fence| gc.dev.destroyFence(fence, null);
        for (self.acquire_semaphores) |sema| gc.dev.destroySemaphore(sema, null);
        for (self.swap_images) |si| si.deinit(gc);

        self.allocator.free(self.frame_fences);
        self.allocator.free(self.acquire_semaphores);
        self.allocator.free(self.swap_images);
    }

    pub fn deinit(self: Swapchain, gc: *const GraphicsContext) void {
        // if we have no swapchain none of these should exist and we can just return
        if (self.handle == .null_handle) return;
        self.deinit_except_swapchain(gc);
        gc.dev.destroySwapchainKHR(self.handle, null);
    }

    pub fn recreate(self: *Swapchain, gc: *const GraphicsContext) !void {
        const allocator = self.allocator;
        const old_handle = self.handle;
        self.deinit_except_swapchain(gc);

        self.handle = .null_handle;
        self.* = init_recycle(gc, allocator, gc.get_window_size(), old_handle) catch |err| switch (err) {
            error.SwachainCreationFailed => {
                gc.dev.destroySwapchainKHR(old_handle, null);
                return err;
            },
            else => return err,
        };
    }

    pub fn present(self: *Swapchain, gc: *const GraphicsContext, pipeline: Pipeline, buffers: Buffers) !PresentState {
        const frame_fence = self.frame_fences[self.frame_index];
        const acquire_semaphore = self.acquire_semaphores[self.frame_index];
        const cmdbuf = buffers.command_buffers[self.frame_index];

        _ = try gc.dev.waitForFences(1, @ptrCast(&frame_fence), .true, std.math.maxInt(u64));
        try gc.dev.resetFences(1, @ptrCast(&frame_fence));

        const acquire_result = try gc.dev.acquireNextImageKHR(
            self.handle,
            std.math.maxInt(u64),
            acquire_semaphore,
            .null_handle,
        );

        const current = self.swap_images[acquire_result.image_index];

        try buffers.record_command_buffer(acquire_result.image_index, self.frame_index, gc, self.*, pipeline);

        const wait_stage = vk.PipelineStageFlags{ .color_attachment_output_bit = true };
        const submit_info = vk.SubmitInfo{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&acquire_semaphore),
            .p_wait_dst_stage_mask = @ptrCast(&wait_stage),
            .command_buffer_count = 1,
            .p_command_buffers = @ptrCast(&cmdbuf),
            .signal_semaphore_count = 1,
            .p_signal_semaphores = @ptrCast(&current.render_finished),
        };

        try gc.dev.queueSubmit(gc.graphics_queue.handle, 1, @ptrCast(&submit_info), frame_fence);

        const present_info = vk.PresentInfoKHR{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&current.render_finished),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&self.handle),
            .p_image_indices = @ptrCast(&acquire_result.image_index),
            .p_results = null,
        };

        const present_result = try gc.dev.queuePresentKHR(gc.present_queue.handle, @ptrCast(&present_info));

        self.frame_index = (self.frame_index + 1) % frames_in_flight;

        return switch (present_result) {
            .success => {
                return switch (acquire_result.result) {
                    .success => .optimal,
                    .suboptimal_khr => .suboptimal,
                    .not_ready => .suboptimal,
                    else => unreachable,
                };
            },
            .suboptimal_khr => .suboptimal,
            else => unreachable,
        };
    }
};

const SwapImage = struct {
    image: vk.Image,
    view: vk.ImageView,
    render_finished: vk.Semaphore,

    fn init(gc: *const GraphicsContext, image: vk.Image, format: vk.Format) !SwapImage {
        const view = try gc.dev.createImageView(&.{
            .image = image,
            .view_type = .@"2d",
            .format = format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = .{
                .aspect_mask = .{ .color_bit = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);
        errdefer gc.dev.destroyImageView(view, null);

        const render_finished = try gc.dev.createSemaphore(&.{}, null);
        errdefer gc.dev.destroySemaphore(render_finished, null);

        return SwapImage{
            .image = image,
            .view = view,
            .render_finished = render_finished,
        };
    }

    fn deinit(self: SwapImage, gc: *const GraphicsContext) void {
        gc.dev.destroyImageView(self.view, null);
        gc.dev.destroySemaphore(self.render_finished, null);
    }
};

fn init_semaphores(count: usize, gc: *const GraphicsContext, allocator: Allocator) ![]vk.Semaphore {
    const semaphores = try allocator.alloc(vk.Semaphore, count);
    errdefer allocator.free(semaphores);

    var i: usize = 0;
    errdefer for (semaphores) |semaphore| gc.dev.destroySemaphore(semaphore, null);

    for (semaphores) |*semaphore| {
        semaphore.* = try gc.dev.createSemaphore(&.{}, null);
        i += 1;
    }

    return semaphores;
}

fn init_fences(count: usize, gc: *const GraphicsContext, allocator: Allocator) ![]vk.Fence {
    const fences = try allocator.alloc(vk.Fence, count);
    errdefer allocator.free(fences);

    var i: usize = 0;
    errdefer for (fences) |fence| gc.dev.destroyFence(fence, null);

    for (fences) |*fence| {
        fence.* = try gc.dev.createFence(&.{ .flags = .{ .signaled_bit = true } }, null);
        i += 1;
    }

    return fences;
}

fn init_swapchain_images(gc: *const GraphicsContext, swapchain: vk.SwapchainKHR, format: vk.Format, allocator: Allocator) ![]SwapImage {
    const images = try gc.dev.getSwapchainImagesAllocKHR(swapchain, allocator);
    defer allocator.free(images);

    const swap_images = try allocator.alloc(SwapImage, images.len);
    errdefer allocator.free(swap_images);

    var i: usize = 0;
    errdefer for (swap_images[0..i]) |si| si.deinit(gc);

    for (images) |image| {
        swap_images[i] = try SwapImage.init(gc, image, format);
        i += 1;
    }

    return swap_images;
}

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
