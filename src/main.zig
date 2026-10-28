const std = @import("std");
const builtin = @import("builtin");

const error_out = builtin.mode == .debug or builtin.mode == .safe;

const tutorial = @import("tutorial_app.zig");

pub fn main(init: std.process.Init) !void {
    var app = tutorial.TutorialApp.init(
        init.gpa,
        init.arena,
        init.io,
    ) catch |err| {
        if (error_out) return err;
    };
    defer app.deinit();

    app.run() catch |err| {
        if (error_out) return err;
    };
}
