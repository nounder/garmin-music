const std = @import("std");
const garmin_music = @import("garmin_music");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    var stdout_buffer: [4096]u8 = undefined;
    var stderr_buffer: [4096]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buffer);

    const exit_code = garmin_music.run(allocator, args, &stdout_writer.interface, &stderr_writer.interface) catch |err| {
        try stderr_writer.interface.print("error: {s}\n", .{@errorName(err)});
        try stderr_writer.interface.flush();
        return err;
    };

    try stdout_writer.interface.flush();
    try stderr_writer.interface.flush();

    if (exit_code != 0) std.process.exit(exit_code);
}
