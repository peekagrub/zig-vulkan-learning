const std = @import("std");

const Swapchain = @import("swapchain.zig").Swapchain;
const GraphicsContext = @import("graphics_context.zig").GraphicsContext;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

const log = std.log.scoped(.app);

pub const TutorialApp = struct {
    const Self = @This();

    gc: GraphicsContext,
    swapchain: Swapchain,

    pub fn init(gpa: Allocator, heap: *ArenaAllocator, io: Io) !Self {
        return initInner(gpa, heap, io) catch |err| {
            log.err("Failed to init the app. Error: {s}", .{@errorName(err)});
            return err;
        };
    }

    fn initInner(gpa: Allocator, heap: *ArenaAllocator, io: Io) !Self {
        const gc = try GraphicsContext.init(gpa, heap.allocator(), io);
        errdefer gc.deinit();

        var swapchain = try Swapchain.init(
            gc.instance,
            gc.device,
            gc.physical_device,
            gc.surface,
            gc.getFramebufferExtent(),
            gc.queue_allocation,
            gpa,
            heap.allocator(),
        );
        errdefer swapchain.deinit();

        return Self{
            .gc = gc,
            .swapchain = swapchain,
        };
    }

    pub fn run(self: *Self) !void {
        self.runInner() catch |err| {
            log.err("Problem while running the app. Error: {s}", .{@errorName(err)});
            return err;
        };
    }

    fn runInner(self: *Self) !void {
        _ = self; // autofix
        return error.NotImplemented;
    }

    pub fn deinit(self: *Self) void {
        self.swapchain.deinit();
        self.gc.deinit();
    }
};
