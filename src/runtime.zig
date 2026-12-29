const zig = @import("std");

pub const std = struct {
    pub const io = struct {
        pub fn println(str: []const u8) void {
            const handle = zig.Io.Threaded.global_single_threaded.io();

            const stdout = zig.Io.File.stdout();

            stdout.writeStreamingAll(handle, str) catch return;

            stdout.writeStreamingAll(handle, "\n") catch return;
        }
    };
};
