const std = @import("std");
const builtin = @import("builtin");

const tutorial = @import("tutorial_app.zig");

pub fn main(init: std.process.Init) !void {
    var app = tutorial.TutorialApp.init(
        init.gpa,
        init.arena,
        init.io,
    ) catch |err| {
        return err;
    };
    defer app.deinit();

    app.run() catch |err| {
        return err;
    };
}
