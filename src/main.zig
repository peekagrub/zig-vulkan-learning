const std = @import("std");
const tutorial = @import("tutorial_app.zig");

const log = std.log.scoped(.main);

pub fn main(init: std.process.Init) !void {
    var app = tutorial.TutorialApp.init(
        init.gpa,
        init.arena,
        init.io,
    ) catch |err| {
        log.err("Failed to init the app. Error: {s}", .{@errorName(err)});
        return err;
    };
    defer app.deinit();

    app.run() catch |err| {
        log.err("Problem while running the app. Error: {s}", .{@errorName(err)});
        return err;
    };
}
