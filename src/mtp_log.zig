// Runtime log handler for libmtp.
//
// Exports a C-callable mtp_log(level, format, ...) that libmtp's LIBMTP_INFO
// and LIBMTP_ERROR macros are redirected to (via src/libmtp_quiet.h).
//
// By default the handler is null and all messages are dropped (zero cost
// beyond a null pointer check). Call setHandler() to route messages through
// a Zig callback — e.g. the --verbose flag sets a stderr handler that
// prefixes each line with "mtp info:" or "mtp error:".

const std = @import("std");

const c = @cImport({
    @cInclude("stdio.h");
});

pub const Level = enum(c_int) {
    info = 0,
    err = 1,
};

const Handler = *const fn (Level, [*:0]const u8) void;

var handler: ?Handler = null;

pub fn setHandler(h: ?Handler) void {
    handler = h;
}

export fn mtp_log(level: c_int, format: [*:0]const u8, ...) callconv(.c) void {
    const h = handler orelse return;

    var buf: [1024]u8 = undefined;
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    const n = c.vsnprintf(&buf, buf.len, format, ap);
    if (n <= 0) return;
    const len: usize = @intCast(@min(n, @as(c_int, @intCast(buf.len - 1))));
    buf[len] = 0;
    h(
        if (level == 1) .err else .info,
        @ptrCast(&buf),
    );
}
