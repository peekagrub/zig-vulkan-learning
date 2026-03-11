const std = @import("std");
const sdl = @import("sdl2");
const vk = @import("vulkan");

const Allocator = std.mem.Allocator;

pub const VulkanEngine = struct {
    is_initialized: bool,
    frame_number: u32,
    stop_rendering: bool,
    extent: vk.Extent2D,
    window: sdl.Window,

    pub fn init(allocator: Allocator, app_name: [:0]const u8) !VulkanEngine {
        _ = allocator; // autofix
        try sdl.init(.{ .video = true });

        const extent = vk.Extent2D{ .width = 800, .height = 600 };

        const window_flags = sdl.WindowFlags{ .context = .vulkan };
        const window = try sdl.createWindow(app_name, sdl.WindowPosition.default, sdl.WindowPosition.default, extent.width, extent.height, window_flags);

        return VulkanEngine{
            .is_initialized = true,
            .frame_number = 0,
            .stop_rendering = false,
            .extent = extent,
            .window = window,
        };
    }

    pub fn run(self: *VulkanEngine) void {
        var quit = false;

        while (!quit) {
            while (sdl.pollEvent()) |event| {
                switch (event) {
                    .quit => {
                        quit = true;
                    },
                    .window => {
                        switch (event.window.type) {
                            .minimized => {
                                self.stop_rendering = true;
                            },
                            .maximized => {
                                self.stop_rendering = false;
                            },
                            else => {},
                        }
                    },
                    else => {},
                }
            }

            if (self.stop_rendering) {
                const ms = 100;
                const ns = std.time.ns_per_ms * ms;
                std.Thread.sleep(ns);
            }

            self.draw();
        }
    }

    fn draw(self: *VulkanEngine) void {
        _ = self; // autofix
    }

    pub fn deinit(self: *VulkanEngine) void {
        if (self.is_initialized) {
            self.window.destroy();
        }
    }
};
