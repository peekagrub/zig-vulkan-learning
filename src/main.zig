const std = @import("std");
const builtin = @import("builtin");

const error_out = builtin.mode == .debug or builtin.mode == .safe;

const tutorial = @import("tutorial_app.zig");

pub fn main(init: std.process.Init) !void {
    if (error_out) {
        var app = try tutorial.TutorialApp.init(
            init.gpa,
            init.arena,
            init.io,
        );
        defer app.deinit();

        try app.run();
    } else {
        var app = tutorial.TutorialApp.init(
            init.gpa,
            init.arena,
            init.io,
        ) catch return;
        defer app.deinit();

        app.run() catch return;
    }
}
