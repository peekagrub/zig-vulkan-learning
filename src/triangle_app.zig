const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;
const Buffers = @import("buffers.zig").Buffers;

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const TriangleApp = struct {
    io: Io,

    gc: GraphicsContext,
    swapchain: Swapchain,
    pipeline: Pipeline,
    buffers: Buffers,

    pub fn init(allocator: Allocator, io: Io) !TriangleApp {
        var self: TriangleApp = undefined;

        self.io = io;

        self.gc = try GraphicsContext.init(allocator);
        self.swapchain = try Swapchain.init(&self.gc, allocator, self.gc.get_window_size());
        self.pipeline = try Pipeline.init(&self.gc, self.swapchain);
        self.buffers = try Buffers.init(&self.gc, self.swapchain, self.pipeline, allocator, io);

        return self;
    }

    pub fn deinit(self: *TriangleApp) void {
        self.swapchain.wait_for_fences(&self.gc) catch {};
        self.gc.dev.deviceWaitIdle() catch {};

        self.buffers.deinit(&self.gc);
        self.pipeline.deinit(&self.gc);
        self.swapchain.deinit(&self.gc);
        self.gc.deinit();
    }

    pub fn run(self: *TriangleApp) !void {
        var buffer: [256]u8 = undefined;

        var prev_time: Io.Timestamp = .now(self.io, .cpu_process);
        var stdout = std.Io.File.stdout().writer(self.io, &buffer);
        _ = try stdout.interface.write("\u{1b}[?25l");
        defer _ = stdout.interface.write("\u{1b}[?25h") catch {};

        var frame_counter: u64 = 0;

        var state: Swapchain.PresentState = .optimal;
        var old_extent = self.gc.get_window_size();

        while (!self.gc.window.shouldClose()) : (frame_counter += 1) {
            const current_extent = self.gc.get_window_size();

            if (current_extent.width == 0 or current_extent.height == 0) {
                @branchHint(.unlikely);
                glfw.pollEvents();
                continue;
            }

            if (state == .suboptimal or old_extent.width != current_extent.width or old_extent.height != current_extent.height) {
                @branchHint(.unlikely);
                try self.gc.wait_on_present_queue();

                old_extent = current_extent;
                try self.swapchain.recreate(&self.gc);
                try self.buffers.recreate(&self.gc, self.swapchain, self.pipeline);
            }

            state = self.swapchain.present(&self.gc, self.buffers, self.pipeline, self.io) catch |err| switch (err) {
                error.OutOfDateKHR => .suboptimal,
                else => |narrow| return narrow,
            };
            glfw.pollEvents();

            if (frame_counter & 0x7f == 0) {
                const now: Io.Timestamp = .now(self.io, .cpu_process);
                const duration = prev_time.durationTo(now);
                const float_frame_counter: f64 = @floatFromInt(frame_counter);
                const fps: f64 = float_frame_counter / (@as(f64, @floatFromInt(duration.toNanoseconds())) / std.time.ns_per_s);
                try stdout.interface.print("FPS: {d:.3}\r", .{fps});

                frame_counter = 0;
                prev_time = now;
            }
        }

        try stdout.interface.writeByte('\n');
        try stdout.interface.flush();
    }
};
