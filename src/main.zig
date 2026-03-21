const std = @import("std");
const garmin_music = @import("garmin_music");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var arg_it = try std.process.argsWithAllocator(allocator);
    defer arg_it.deinit();

    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(allocator);
    while (arg_it.next()) |arg| {
        try args.append(allocator, arg);
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stderr_buffer: [4096]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buffer);

    const exit_code = garmin_music.run(allocator, args.items, &stdout_writer.interface, &stderr_writer.interface) catch |err| {
        try stdout_writer.interface.flush();
        switch (err) {
            error.InvalidArguments => {
                try stderr_writer.interface.flush();
                std.process.exit(2);
            },
            error.NoDevice => {
                try stderr_writer.interface.flush();
                std.process.exit(1);
            },
            else => {
                try stderr_writer.interface.print("error: {s}\n", .{@errorName(err)});
                try stderr_writer.interface.flush();
                std.process.exit(1);
            },
        }
    };

    try stdout_writer.interface.flush();
    try stderr_writer.interface.flush();

    if (exit_code != 0) std.process.exit(exit_code);
}
