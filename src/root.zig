const std = @import("std");
pub const mtp_log = @import("mtp_log.zig");

pub const c = @cImport({
    @cInclude("stdlib.h");
    @cInclude("libmtp.h");
    @cInclude("libusb.h");
});

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !u8 {
    if (args.len < 2 or std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h")) {
        try printUsage(stdout);
        return 0;
    }

    // Parse global flags before the subcommand
    var cmd_start: usize = 1;
    while (cmd_start < args.len) {
        if (std.mem.eql(u8, args[cmd_start], "-v") or std.mem.eql(u8, args[cmd_start], "--verbose")) {
            mtp_log.setHandler(stderrLogHandler);
            cmd_start += 1;
        } else break;
    }

    if (cmd_start >= args.len) {
        try printUsage(stdout);
        return 0;
    }

    c.LIBMTP_Init();

    const sub_args = args[cmd_start + 1 ..];

    if (std.mem.eql(u8, args[cmd_start], "doctor")) {
        try cmdDoctor(stdout, stderr);
        return 0;
    }
    if (std.mem.eql(u8, args[cmd_start], "info")) {
        try withDevice(.cached, stdout, stderr, cmdInfo);
        return 0;
    }
    if (std.mem.eql(u8, args[cmd_start], "track")) {
        try cmdTrack(sub_args, stdout, stderr);
        return 0;
    }
    if (std.mem.eql(u8, args[cmd_start], "upload")) {
        try withDeviceAndAllocArgs(.cached, allocator, sub_args, stdout, stderr, cmdUpload);
        return 0;
    }
    if (std.mem.eql(u8, args[cmd_start], "playlist")) {
        try cmdPlaylist(allocator, sub_args, stdout, stderr);
        return 0;
    }

    try stderr.print("Unknown command: {s}\n\n", .{args[cmd_start]});
    try printUsage(stdout);
    return 1;
}

fn printUsage(stdout: anytype) !void {
    try stdout.writeAll(
        \\Usage:
        \\  garmin-music doctor
        \\  garmin-music info
        \\  garmin-music track list [-q] [-f <pattern>] [-n]
        \\  garmin-music track delete <file-id|filename|--all>
        \\  garmin-music upload [-p <playlist>] <file> [file...]
        \\  garmin-music playlist list
        \\  garmin-music playlist show <playlist-file-id|playlist-filename>
        \\  garmin-music playlist write <playlist-name> <file-id|filename> [more...]
        \\  garmin-music playlist delete <playlist-file-id|playlist-filename>
        \\
    );
}

fn printPlaylistUsage(stdout: anytype) !void {
    try stdout.writeAll(
        \\Usage:
        \\  garmin-music playlist list
        \\  garmin-music playlist show <playlist-file-id|playlist-filename>
        \\  garmin-music playlist write <playlist-name> <file-id|filename> [more...]
        \\  garmin-music playlist delete <playlist-file-id|playlist-filename>
        \\
    );
}

fn printTrackUsage(stderr: anytype) !void {
    try stderr.writeAll(
        \\Usage:
        \\  garmin-music track list [-q] [-f <pattern>] [-n]
        \\  garmin-music track delete <file-id|filename|--all>
        \\
    );
}

fn cmdTrack(args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len == 0) {
        try stderr.writeAll("track requires a subcommand\n");
        try printTrackUsage(stderr);
        return error.InvalidArguments;
    }

    if (std.mem.eql(u8, args[0], "list")) {
        try withDeviceAndArgs(.cached, args[1..], stdout, stderr, cmdTrackList);
        return;
    }
    if (std.mem.eql(u8, args[0], "delete")) {
        try withDeviceAndArgs(.cached, args[1..], stdout, stderr, cmdTrackDelete);
        return;
    }

    try stderr.print("Unknown track subcommand: {s}\n", .{args[0]});
    try printTrackUsage(stderr);
    return error.InvalidArguments;
}

const garmin_vendor_id = 0x091e;

fn cmdDoctor(stdout: anytype, stderr: anytype) !void {
    const maybe_device = openFirstDevice(.cached);
    if (maybe_device == null) {
        try diagnoseMtpFailure(stdout, stderr);
        return;
    }
    const device = maybe_device.?;
    defer c.LIBMTP_Release_Device(device);

    const manufacturer_ptr = c.LIBMTP_Get_Manufacturername(device);
    const model_ptr = c.LIBMTP_Get_Modelname(device);
    const version_ptr = c.LIBMTP_Get_Deviceversion(device);
    defer if (manufacturer_ptr != null) c.free(manufacturer_ptr);
    defer if (model_ptr != null) c.free(model_ptr);
    defer if (version_ptr != null) c.free(version_ptr);

    try stdout.print("Manufacturer: {s}\n", .{cString(manufacturer_ptr)});
    try stdout.print("Model: {s}\n", .{cString(model_ptr)});
    try stdout.print("Version: {s}\n", .{cString(version_ptr)});
}

fn cmdInfo(device: *c.LIBMTP_mtpdevice_t, _: []const []const u8, stdout: anytype, _: anytype) !void {
    const manufacturer = c.LIBMTP_Get_Manufacturername(device);
    const model = c.LIBMTP_Get_Modelname(device);
    const version = c.LIBMTP_Get_Deviceversion(device);
    const serial = c.LIBMTP_Get_Serialnumber(device);
    const friendly = c.LIBMTP_Get_Friendlyname(device);
    defer if (manufacturer != null) c.free(manufacturer);
    defer if (model != null) c.free(model);
    defer if (version != null) c.free(version);
    defer if (serial != null) c.free(serial);
    defer if (friendly != null) c.free(friendly);

    try stdout.print("Manufacturer:  {s}\n", .{cString(manufacturer)});
    try stdout.print("Model:         {s}\n", .{cString(model)});
    try stdout.print("Version:       {s}\n", .{cString(version)});
    try stdout.print("Serial:        {s}\n", .{cString(serial)});
    if (friendly != null) try stdout.print("Friendly name: {s}\n", .{cString(friendly)});

    var max_level: u8 = 0;
    var cur_level: u8 = 0;
    if (c.LIBMTP_Get_Batterylevel(device, &max_level, &cur_level) == 0) {
        try stdout.print("Battery:       {d}%\n", .{cur_level});
    }

    if (c.LIBMTP_Get_Storage(device, c.LIBMTP_STORAGE_SORTBY_NOTSORTED) == 0) {
        var storage: ?*c.LIBMTP_devicestorage_t = device.*.storage;
        while (storage) |s| : (storage = s.*.next) {
            const desc = cString(s.*.StorageDescription);
            const used = s.*.MaxCapacity - s.*.FreeSpaceInBytes;
            try stdout.print("\nStorage: {s}\n", .{desc});
            try stdout.writeAll("  Total: ");
            try printSize(stdout, s.*.MaxCapacity);
            try stdout.writeAll("\n  Used:  ");
            try printSize(stdout, used);
            try stdout.writeAll("\n  Free:  ");
            try printSize(stdout, s.*.FreeSpaceInBytes);
            try stdout.writeAll("\n");
        }
    }

    // Build folder_id -> name map from folder tree
    const folders = c.LIBMTP_Get_Folder_List(device);
    defer if (folders != null) c.LIBMTP_destroy_folder_t(folders);

    // Scan all files, bucket by folder + extension
    var files = listMusicEntries(device);
    defer destroyFileList(files);

    const Bucket = struct { count: u32, bytes: u64 };
    var by_folder = std.StringHashMap(Bucket).init(std.heap.c_allocator);
    defer by_folder.deinit();
    var by_ext = std.StringHashMap(Bucket).init(std.heap.c_allocator);
    defer by_ext.deinit();
    var total_files: u32 = 0;
    var total_bytes: u64 = 0;

    while (files) |file| : (files = file.next) {
        const name = cString(file.filename);
        const size = file.filesize;
        total_files += 1;
        total_bytes += size;

        // By folder
        const folder_name = folderNameById(folders, file.parent_id) orelse "/";
        by_folder.ensureUnusedCapacity(1) catch break;
        const fg = by_folder.getOrPutAssumeCapacity(folder_name);
        if (fg.found_existing) {
            fg.value_ptr.count += 1;
            fg.value_ptr.bytes += size;
        } else {
            fg.value_ptr.* = .{ .count = 1, .bytes = size };
        }

        // By extension
        const ext = if (std.mem.lastIndexOfScalar(u8, name, '.')) |dot| name[dot..] else "(none)";
        by_ext.ensureUnusedCapacity(1) catch break;
        const eg = by_ext.getOrPutAssumeCapacity(ext);
        if (eg.found_existing) {
            eg.value_ptr.count += 1;
            eg.value_ptr.bytes += size;
        } else {
            eg.value_ptr.* = .{ .count = 1, .bytes = size };
        }
    }

    try stdout.print("\nFiles: {d} (", .{total_files});
    try printSize(stdout, total_bytes);
    try stdout.writeAll(")\n");

    if (by_folder.count() > 0) {
        try stdout.writeAll("\nBy folder:\n");
        var fit = by_folder.iterator();
        while (fit.next()) |entry| {
            try stdout.print("  /{s}: {d} files, ", .{ entry.key_ptr.*, entry.value_ptr.count });
            try printSize(stdout, entry.value_ptr.bytes);
            try stdout.writeAll("\n");
        }
    }

    if (by_ext.count() > 0) {
        try stdout.writeAll("\nBy type:\n");
        var eit = by_ext.iterator();
        while (eit.next()) |entry| {
            try stdout.print("  {s}: {d} files, ", .{ entry.key_ptr.*, entry.value_ptr.count });
            try printSize(stdout, entry.value_ptr.bytes);
            try stdout.writeAll("\n");
        }
    }
}

const HumanSize = struct {
    value: u64,
    unit: []const u8,
};

fn humanSize(bytes: u64) HumanSize {
    if (bytes >= 1024 * 1024) return .{ .value = bytes / (1024 * 1024), .unit = "MB" };
    if (bytes >= 1024) return .{ .value = bytes / 1024, .unit = "KB" };
    return .{ .value = bytes, .unit = "B" };
}

fn printSize(stdout: anytype, bytes: u64) !void {
    const h = humanSize(bytes);
    try stdout.print("{d} {s}", .{ h.value, h.unit });
}

fn folderNameById(root: ?*c.LIBMTP_folder_t, id: u32) ?[]const u8 {
    var current = root;
    while (current) |node| : (current = node.*.sibling) {
        if (node.*.folder_id == id and node.*.name != null) return cString(node.*.name);
        if (folderNameById(node.*.child, id)) |found| return found;
    }
    return null;
}

fn diagnoseMtpFailure(stdout: anytype, stderr: anytype) !void {
    // Report MTP-level detection result
    var raw_devices: [*c]c.LIBMTP_raw_device_t = null;
    var raw_count: c_int = 0;
    const mtp_err = c.LIBMTP_Detect_Raw_Devices(&raw_devices, &raw_count);
    defer if (raw_devices != null) c.LIBMTP_FreeMemory(raw_devices);

    if (mtp_err == c.LIBMTP_ERROR_NONE and raw_count > 0) {
        // Raw device detected but LIBMTP_Open failed (claim_interface error)
        const raw = raw_devices[0];
        try stdout.print("Garmin MTP device detected: vid:pid 0x{x:0>4}:0x{x:0>4}, bus {d} dev {d}\n", .{
            raw.device_entry.vendor_id,
            raw.device_entry.product_id,
            raw.bus_location,
            raw.devnum,
        });
        try stderr.writeAll(
            "Failed to open device (libusb_claim_interface failed).\n" ++
                "Another process may hold the USB interface (Garmin Express, Android File Transfer, etc.).\n" ++
                "Close competing apps, or unplug and reconnect the device.\n",
        );
        return;
    }

    try stderr.print("MTP detection: {s} ({d} raw devices)\n", .{
        mtpErrorName(mtp_err), raw_count,
    });

    // Enumerate USB bus via libusb for low-level diagnostics
    var ctx: ?*c.libusb_context = null;
    if (c.libusb_init(&ctx) != 0) {
        try stderr.writeAll("Failed to init libusb.\n");
        return;
    }
    defer c.libusb_exit(ctx);

    var devs: [*c]?*c.libusb_device = null;
    const n = c.libusb_get_device_list(ctx, &devs);
    if (n < 0) {
        try stderr.writeAll("Failed to enumerate USB devices.\n");
        return;
    }
    defer c.libusb_free_device_list(devs, 1);

    var garmin_found = false;
    var i: usize = 0;
    while (i < @as(usize, @intCast(n))) : (i += 1) {
        const dev = devs[i] orelse continue;
        var desc: c.libusb_device_descriptor = undefined;
        if (c.libusb_get_device_descriptor(dev, &desc) != 0) continue;

        if (desc.idVendor == garmin_vendor_id) {
            garmin_found = true;
            try stdout.print(
                "Garmin USB device: bus {d} addr {d}, " ++
                    "vid:pid 0x{x:0>4}:0x{x:0>4}, " ++
                    "class {d}, subclass {d}, protocol {d}\n",
                .{
                    c.libusb_get_bus_number(dev),
                    c.libusb_get_device_address(dev),
                    desc.idVendor,
                    desc.idProduct,
                    desc.bDeviceClass,
                    desc.bDeviceSubClass,
                    desc.bDeviceProtocol,
                },
            );

            if (desc.bDeviceProtocol == 255) {
                try stderr.writeAll(
                    "Device is in Garmin/vendor-specific USB mode (protocol 255), not MTP.\n" ++
                        "On the watch: Settings > System > USB Mode > Media Transfer (MTP)\n",
                );
            } else if (desc.bDeviceClass == 0x08) {
                try stderr.writeAll(
                    "Device is in USB Mass Storage mode, not MTP.\n" ++
                        "On the watch: Settings > System > USB Mode > Media Transfer (MTP)\n",
                );
            }
        }
    }

    if (!garmin_found) {
        try stderr.writeAll("No Garmin USB device on bus (vendor 0x091e). Is it plugged in?\n");
    }
}

fn mtpErrorName(err: c_uint) []const u8 {
    return switch (err) {
        c.LIBMTP_ERROR_NONE => "OK",
        c.LIBMTP_ERROR_NO_DEVICE_ATTACHED => "NO_DEVICE_ATTACHED",
        c.LIBMTP_ERROR_GENERAL => "GENERAL",
        c.LIBMTP_ERROR_PTP_LAYER => "PTP_LAYER",
        c.LIBMTP_ERROR_USB_LAYER => "USB_LAYER",
        c.LIBMTP_ERROR_MEMORY_ALLOCATION => "MEMORY_ALLOCATION",
        c.LIBMTP_ERROR_CONNECTING => "CONNECTING",
        c.LIBMTP_ERROR_CANCELLED => "CANCELLED",
        else => "UNKNOWN",
    };
}

fn cmdTrackList(device: *c.LIBMTP_mtpdevice_t, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    var quiet = false;
    var filter: ?[]const u8 = null;
    var negate = false;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "-q")) {
            quiet = true;
        } else if (std.mem.eql(u8, args[i], "-f")) {
            if (i + 1 >= args.len) {
                try stderr.writeAll("-f requires a pattern\n");
                return error.InvalidArguments;
            }
            i += 1;
            filter = args[i];
        } else if (std.mem.eql(u8, args[i], "-n")) {
            negate = true;
        } else {
            try stderr.print("Unknown flag: {s}\n", .{args[i]});
            return error.InvalidArguments;
        }
    }

    const music = try findMusicFolder(device, stderr);
    var files = listMusicEntries(device);
    defer destroyFileList(files);

    var first = true;
    while (files) |file| : (files = file.next) {
        if (file.parent_id != music.folder_id or file.filename == null) continue;
        const name = cString(file.filename);
        if (!isAudioFile(name)) continue;

        if (filter) |pat| {
            const matches = std.ascii.indexOfIgnoreCase(name, pat) != null;
            if (matches == negate) continue;
        }

        if (quiet) {
            if (!first) try stdout.writeAll(" ");
            try stdout.print("{d}", .{file.item_id});
            first = false;
        } else {
            try stdout.print("{d} {s}\n", .{ file.item_id, name });
        }
    }
    if (quiet and !first) try stdout.writeAll("\n");
}

fn cmdTrackDelete(device: *c.LIBMTP_mtpdevice_t, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len == 0) {
        try stderr.writeAll("delete requires at least one argument (file-id, filename, or --all)\n");
        return error.InvalidArguments;
    }

    const music = try findMusicFolder(device, stderr);

    if (args.len == 1 and std.mem.eql(u8, args[0], "--all")) {
        var files = listMusicEntries(device);
        defer destroyFileList(files);
        var deleted: u32 = 0;

        while (files) |file| : (files = file.next) {
            if (file.parent_id != music.folder_id or file.filename == null) continue;
            const name = cString(file.filename);
            if (!isAudioFile(name) and !isPlaylistFile(name)) continue;

            if (c.LIBMTP_Delete_Object(device, file.item_id) != 0) {
                try stderr.print("Failed to delete {s}\n", .{name});
                c.LIBMTP_Clear_Errorstack(device);
            } else {
                try stdout.print("Deleted {s}\n", .{name});
                try stdout.flush();
                deleted += 1;
            }
        }
        try stdout.print("Deleted {d} files.\n", .{deleted});
        return;
    }

    for (args) |arg| {
        const file_id = resolveFileId(device, arg, stderr) catch continue;

        if (c.LIBMTP_Delete_Object(device, file_id) != 0) {
            try stderr.print("Failed to delete {s}\n", .{arg});
            c.LIBMTP_Clear_Errorstack(device);
        } else {
            try stdout.print("Deleted {s}\n", .{arg});
            try stdout.flush();
        }
    }
}

fn cmdUpload(
    allocator: std.mem.Allocator,
    device: *c.LIBMTP_mtpdevice_t,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    var playlist_name: ?[]const u8 = null;
    var file_start: usize = 0;

    // Parse -p / --playlist flag
    while (file_start < args.len) {
        if (std.mem.eql(u8, args[file_start], "-p") or std.mem.eql(u8, args[file_start], "--playlist")) {
            if (file_start + 1 >= args.len) {
                try stderr.writeAll("--playlist requires a name\n");
                return error.InvalidArguments;
            }
            playlist_name = args[file_start + 1];
            file_start += 2;
        } else break;
    }

    const file_args = args[file_start..];
    if (file_args.len == 0) {
        try stderr.writeAll("upload requires at least one file\n");
        return error.InvalidArguments;
    }

    const music = try findMusicFolder(device, stderr);

    // Collect uploaded basenames for playlist
    var uploaded_names = std.ArrayList([]const u8).empty;
    defer {
        for (uploaded_names.items) |name| allocator.free(name);
        uploaded_names.deinit(allocator);
    }

    for (file_args) |path| {
        try uploadLocalFile(device, music, path, null, stdout, stderr);
        if (playlist_name != null) {
            const basename = std.fs.path.basename(path);
            try uploaded_names.append(allocator, try allocator.dupe(u8, basename));
        }
    }

    if (playlist_name) |pl_name| {
        try appendToPlaylist(allocator, device, music, pl_name, uploaded_names.items, stdout);
    }
}

fn appendToPlaylist(
    allocator: std.mem.Allocator,
    device: *c.LIBMTP_mtpdevice_t,
    music: FolderInfo,
    name: []const u8,
    new_entries: []const []const u8,
    stdout: anytype,
) !void {
    const playlist_filename = try normalizePlaylistFilename(allocator, name);
    defer allocator.free(playlist_filename);

    // Read existing playlist content if it exists
    var payload_list = std.ArrayList(u8).empty;
    defer payload_list.deinit(allocator);

    const existing = findPlaylistFileMaybe(device, playlist_filename);
    if (existing) |file| {
        defer c.LIBMTP_destroy_file_t(file);

        // Download existing content
        const existing_content = try downloadPlaylistContent(allocator, device, file);
        defer allocator.free(existing_content);

        if (existing_content.len > 0) {
            try payload_list.appendSlice(allocator, existing_content);
            // Ensure we have a CRLF separator before appending
            if (!std.mem.endsWith(u8, existing_content, "\r\n")) {
                try payload_list.appendSlice(allocator, "\r\n");
            }
        }

        // Delete old file so we can re-upload
        if (c.LIBMTP_Delete_Object(device, file.*.item_id) != 0) {
            c.LIBMTP_Dump_Errorstack(device);
            c.LIBMTP_Clear_Errorstack(device);
            return error.DeleteFailed;
        }
    }

    // Append new entries
    for (new_entries, 0..) |entry, i| {
        try payload_list.appendSlice(allocator, entry);
        if (i + 1 < new_entries.len) {
            try payload_list.appendSlice(allocator, "\r\n");
        }
    }

    const payload = try payload_list.toOwnedSlice(allocator);
    defer allocator.free(payload);

    const temp_path = try writeTempPlaylistFile(allocator, playlist_filename, payload);
    defer allocator.free(temp_path);
    defer std.fs.deleteFileAbsolute(temp_path) catch {};

    const remote_name = try std.heap.c_allocator.dupeZ(u8, playlist_filename);
    const local_name = try std.heap.c_allocator.dupeZ(u8, temp_path);
    defer std.heap.c_allocator.free(local_name);

    const file = c.LIBMTP_new_file_t() orelse return error.OutOfMemory;
    defer c.LIBMTP_destroy_file_t(file);

    file.*.filesize = payload.len;
    file.*.filename = remote_name.ptr;
    file.*.filetype = c.LIBMTP_FILETYPE_UNKNOWN;
    file.*.parent_id = music.folder_id;
    file.*.storage_id = music.storage_id;

    if (c.LIBMTP_Send_File_From_File(device, local_name.ptr, file, null, null) != 0) {
        c.LIBMTP_Dump_Errorstack(device);
        c.LIBMTP_Clear_Errorstack(device);
        return error.UploadFailed;
    }

    try stdout.print("Updated playlist /Music/{s}\n", .{playlist_filename});
}

fn downloadPlaylistContent(
    allocator: std.mem.Allocator,
    device: *c.LIBMTP_mtpdevice_t,
    file: *c.LIBMTP_file_t,
) ![]u8 {
    const temp_path = try std.fmt.allocPrint(allocator, "/tmp/garmin-dl-{d}", .{std.time.timestamp()});
    defer allocator.free(temp_path);
    defer std.fs.deleteFileAbsolute(temp_path) catch {};

    const zpath = try std.heap.c_allocator.dupeZ(u8, temp_path);
    defer std.heap.c_allocator.free(zpath);

    if (c.LIBMTP_Get_File_To_File(device, file.*.item_id, zpath.ptr, null, null) != 0) {
        c.LIBMTP_Dump_Errorstack(device);
        c.LIBMTP_Clear_Errorstack(device);
        return error.DownloadFailed;
    }

    const f = try std.fs.openFileAbsolute(temp_path, .{});
    defer f.close();
    return try f.readToEndAlloc(allocator, 1024 * 1024);
}

fn cmdPlaylist(allocator: std.mem.Allocator, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len == 0) {
        try stderr.writeAll("playlist requires a subcommand\n");
        try printPlaylistUsage(stderr);
        return error.InvalidArguments;
    }

    if (std.mem.eql(u8, args[0], "list")) {
        try withDeviceAndArgs(.cached, args[1..], stdout, stderr, cmdPlaylistListFiles);
        return;
    }
    if (std.mem.eql(u8, args[0], "show")) {
        try withDeviceAndAllocArgs(.cached, allocator, args[1..], stdout, stderr, cmdPlaylistShow);
        return;
    }
    if (std.mem.eql(u8, args[0], "delete")) {
        try withDeviceAndArgs(.cached, args[1..], stdout, stderr, cmdPlaylistDeleteFile);
        return;
    }
    if (std.mem.eql(u8, args[0], "write")) {
        try withDeviceAndAllocArgs(.cached, allocator, args[1..], stdout, stderr, cmdPlaylistWriteFile);
        return;
    }

    try stderr.print("Unknown playlist subcommand: {s}\n", .{args[0]});
    try printPlaylistUsage(stderr);
    return error.InvalidArguments;
}

fn cmdPlaylistListFiles(device: *c.LIBMTP_mtpdevice_t, _: []const []const u8, stdout: anytype, stderr: anytype) !void {
    const music = try findMusicFolder(device, stderr);
    var files = listMusicEntries(device);
    var found = false;
    defer destroyFileList(files);

    while (files) |file| : (files = file.next) {
        if (file.parent_id == music.folder_id and file.filename != null and isPlaylistFile(cString(file.filename))) {
            found = true;
            try stdout.print("{d} {s} ({d} bytes)\n", .{
                file.item_id,
                cString(file.filename),
                file.filesize,
            });
        }
    }

    if (!found) {
        try stdout.writeAll("No playlist files in /Music.\n");
    }
}

fn cmdPlaylistShow(
    allocator: std.mem.Allocator,
    device: *c.LIBMTP_mtpdevice_t,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    if (args.len != 1) {
        try stderr.writeAll("playlist show requires exactly one argument\n");
        return error.InvalidArguments;
    }

    const file = try findPlaylistFile(device, args[0], stderr);
    defer c.LIBMTP_destroy_file_t(file);

    const content = try downloadPlaylistContent(allocator, device, file);
    defer allocator.free(content);

    try stdout.writeAll(content);
    if (content.len > 0 and !std.mem.endsWith(u8, content, "\n")) {
        try stdout.writeAll("\n");
    }
}

fn cmdPlaylistDeleteFile(device: *c.LIBMTP_mtpdevice_t, args: []const []const u8, stdout: anytype, stderr: anytype) !void {
    if (args.len != 1) {
        try stderr.writeAll("playlist delete requires exactly one argument\n");
        return error.InvalidArguments;
    }

    const file = try findPlaylistFile(device, args[0], stderr);
    defer c.LIBMTP_destroy_file_t(file);

    if (c.LIBMTP_Delete_Object(device, file.*.item_id) != 0) {
        c.LIBMTP_Dump_Errorstack(device);
        c.LIBMTP_Clear_Errorstack(device);
        return error.DeleteFailed;
    }

    try stdout.print("Deleted playlist file {d}: {s}\n", .{ file.*.item_id, cString(file.*.filename) });
}

fn cmdPlaylistWriteFile(
    allocator: std.mem.Allocator,
    device: *c.LIBMTP_mtpdevice_t,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    if (args.len < 2) {
        try stderr.writeAll("playlist write requires a name and at least one track\n");
        return error.InvalidArguments;
    }

    const music = try findMusicFolder(device, stderr);
    const playlist_filename = try normalizePlaylistFilename(allocator, args[0]);
    defer allocator.free(playlist_filename);

    const existing = findPlaylistFileMaybe(device, playlist_filename);
    if (existing) |file| {
        defer c.LIBMTP_destroy_file_t(file);
        if (c.LIBMTP_Delete_Object(device, file.*.item_id) != 0) {
            c.LIBMTP_Dump_Errorstack(device);
            c.LIBMTP_Clear_Errorstack(device);
            return error.DeleteFailed;
        }
    }

    const payload = try buildPlaylistPayload(allocator, device, args[1..], stderr);
    defer allocator.free(payload);

    const temp_path = try writeTempPlaylistFile(allocator, playlist_filename, payload);
    defer allocator.free(temp_path);
    defer std.fs.deleteFileAbsolute(temp_path) catch {};

    const remote_name = try std.heap.c_allocator.dupeZ(u8, playlist_filename);
    const local_name = try std.heap.c_allocator.dupeZ(u8, temp_path);
    defer std.heap.c_allocator.free(local_name);

    const file = c.LIBMTP_new_file_t() orelse return error.OutOfMemory;
    defer c.LIBMTP_destroy_file_t(file);

    file.*.filesize = payload.len;
    file.*.filename = remote_name.ptr;
    file.*.filetype = c.LIBMTP_FILETYPE_UNKNOWN;
    file.*.parent_id = music.folder_id;
    file.*.storage_id = music.storage_id;

    if (c.LIBMTP_Send_File_From_File(device, local_name.ptr, file, null, null) != 0) {
        c.LIBMTP_Dump_Errorstack(device);
        c.LIBMTP_Clear_Errorstack(device);
        return error.UploadFailed;
    }

    try stdout.print("Uploaded playlist file {d} to /Music: {s}\n", .{ file.*.item_id, playlist_filename });
}

fn uploadLocalFile(
    device: *c.LIBMTP_mtpdevice_t,
    music: FolderInfo,
    path: []const u8,
    remote_name_override: ?[]const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    const stat = try statPath(path);
    const basename = remote_name_override orelse std.fs.path.basename(path);

    const zpath = try std.heap.c_allocator.dupeZ(u8, path);
    defer std.heap.c_allocator.free(zpath);

    const zname = try std.heap.c_allocator.dupeZ(u8, basename);
    const file = c.LIBMTP_new_file_t() orelse return error.OutOfMemory;
    defer c.LIBMTP_destroy_file_t(file);

    file.*.filesize = stat.size;
    file.*.filename = zname.ptr;
    file.*.filetype = guessFileType(basename);
    file.*.parent_id = music.folder_id;
    file.*.storage_id = music.storage_id;

    if (c.LIBMTP_Send_File_From_File(device, zpath.ptr, file, null, null) != 0) {
        try stderr.print("Upload failed for {s}\n", .{path});
        c.LIBMTP_Dump_Errorstack(device);
        c.LIBMTP_Clear_Errorstack(device);
        return error.UploadFailed;
    }

    try stdout.print("Uploaded {s} as {s}\n", .{ path, basename });
    try stdout.flush();
}

fn buildPlaylistPayload(
    allocator: std.mem.Allocator,
    device: *c.LIBMTP_mtpdevice_t,
    track_refs: []const []const u8,
    stderr: anytype,
) ![]u8 {
    var list = std.ArrayList(u8).empty;
    errdefer list.deinit(allocator);

    for (track_refs, 0..) |track_ref, index| {
        const file_id = try resolveFileId(device, track_ref, stderr);
        const file = c.LIBMTP_Get_Filemetadata(device, file_id) orelse {
            c.LIBMTP_Clear_Errorstack(device);
            return error.TrackNotFound;
        };
        defer c.LIBMTP_destroy_file_t(file);

        if (file.*.filename == null) return error.TrackNotFound;

        try list.appendSlice(allocator, cString(file.*.filename));
        if (index + 1 < track_refs.len) {
            try list.appendSlice(allocator, "\r\n");
        }
    }

    return list.toOwnedSlice(allocator);
}

fn writeTempPlaylistFile(allocator: std.mem.Allocator, filename: []const u8, payload: []const u8) ![]u8 {
    const temp_name = try std.fmt.allocPrint(allocator, "/tmp/garmin-{d}-{s}", .{
        std.time.timestamp(),
        std.fs.path.basename(filename),
    });
    errdefer allocator.free(temp_name);

    const file = try std.fs.createFileAbsolute(temp_name, .{ .truncate = true });
    defer file.close();
    try file.writeAll(payload);

    return temp_name;
}

const FolderInfo = struct {
    folder_id: u32,
    storage_id: u32,
};

fn findMusicFolder(device: *c.LIBMTP_mtpdevice_t, stderr: anytype) !FolderInfo {
    if (c.LIBMTP_Get_Storage(device, c.LIBMTP_STORAGE_SORTBY_NOTSORTED) != 0) {
        try stderr.writeAll("Could not enumerate device storage.\n");
        c.LIBMTP_Dump_Errorstack(device);
        c.LIBMTP_Clear_Errorstack(device);
        return error.NoMusicFolder;
    }

    if (device.*.default_music_folder != 0 and device.*.default_music_folder != 0xffffffff) {
        return .{
            .folder_id = device.*.default_music_folder,
            .storage_id = if (device.*.storage != null) device.*.storage.*.id else 0,
        };
    }

    const root = c.LIBMTP_Get_Folder_List(device);
    if (root == null) {
        c.LIBMTP_Clear_Errorstack(device);
        try stderr.writeAll("Could not enumerate device folders.\n");
        return error.NoMusicFolder;
    }
    defer c.LIBMTP_destroy_folder_t(root);

    if (findFolderRecursive(root, "Music")) |folder| {
        return .{
            .folder_id = folder.folder_id,
            .storage_id = folder.storage_id,
        };
    }

    try stderr.writeAll("Could not find /Music on the device.\n");
    return error.NoMusicFolder;
}

fn findFolderRecursive(folder: ?*c.LIBMTP_folder_t, wanted: []const u8) ?c.LIBMTP_folder_t {
    var current = folder;
    while (current) |node| : (current = node.*.sibling) {
        if (node.*.name != null and std.mem.eql(u8, cString(node.*.name), wanted)) {
            return node.*;
        }
        if (findFolderRecursive(node.*.child, wanted)) |match| {
            return match;
        }
    }
    return null;
}

fn listMusicEntries(device: *c.LIBMTP_mtpdevice_t) ?*c.LIBMTP_file_t {
    return c.LIBMTP_Get_Filelisting_With_Callback(device, null, null);
}

fn resolveFileId(device: *c.LIBMTP_mtpdevice_t, value: []const u8, stderr: anytype) !u32 {
    if (std.fmt.parseUnsigned(u32, value, 10)) |parsed| {
        return parsed;
    } else |_| {}

    var files = c.LIBMTP_Get_Filelisting_With_Callback(device, null, null);
    defer destroyFileList(files);

    const needle = std.fs.path.basename(value);
    while (files != null) : (files = files.*.next) {
        if (files.*.filename != null and std.ascii.eqlIgnoreCase(cString(files.*.filename), needle)) {
            return files.*.item_id;
        }
    }

    try stderr.print("Could not resolve file on device: {s}\n", .{value});
    return error.TrackNotFound;
}

fn findPlaylistFile(device: *c.LIBMTP_mtpdevice_t, value: []const u8, stderr: anytype) !*c.LIBMTP_file_t {
    return findPlaylistFileMaybe(device, value) orelse {
        try stderr.print("Playlist file not found: {s}\n", .{value});
        return error.PlaylistNotFound;
    };
}

fn findPlaylistFileMaybe(device: *c.LIBMTP_mtpdevice_t, value: []const u8) ?*c.LIBMTP_file_t {
    const music = findMusicFolder(device, std.io.null_writer) catch return null;

    if (std.fmt.parseUnsigned(u32, value, 10)) |wanted_id| {
        const file = c.LIBMTP_Get_Filemetadata(device, wanted_id) orelse {
            c.LIBMTP_Clear_Errorstack(device);
            return null;
        };
        if (file.*.parent_id == music.folder_id and file.*.filename != null and isPlaylistFile(cString(file.*.filename))) {
            return file;
        }
        c.LIBMTP_destroy_file_t(file);
        return null;
    } else |_| {}

    const normalized = normalizePlaylistFilename(std.heap.c_allocator, value) catch return null;
    defer std.heap.c_allocator.free(normalized);

    var files = listMusicEntries(device);
    defer destroyFileList(files);

    while (files) |file| : (files = file.next) {
        if (file.parent_id != music.folder_id or file.filename == null) continue;
        const name = cString(file.filename);
        if (!isPlaylistFile(name)) continue;
        if (std.ascii.eqlIgnoreCase(name, value) or std.ascii.eqlIgnoreCase(name, normalized)) {
            return c.LIBMTP_Get_Filemetadata(device, file.item_id);
        }
    }

    return null;
}

fn destroyFileList(files: ?*c.LIBMTP_file_t) void {
    var current = files;
    while (current) |node| {
        const next = node.*.next;
        node.*.next = null;
        c.LIBMTP_destroy_file_t(node);
        current = next;
    }
}

fn guessFileType(name: []const u8) c.LIBMTP_filetype_t {
    if (std.ascii.endsWithIgnoreCase(name, ".mp3")) return c.LIBMTP_FILETYPE_MP3;
    if (std.ascii.endsWithIgnoreCase(name, ".m4a")) return c.LIBMTP_FILETYPE_M4A;
    if (std.ascii.endsWithIgnoreCase(name, ".m4b")) return c.LIBMTP_FILETYPE_M4A;
    if (std.ascii.endsWithIgnoreCase(name, ".wav")) return c.LIBMTP_FILETYPE_WAV;
    if (std.ascii.endsWithIgnoreCase(name, ".aac")) return c.LIBMTP_FILETYPE_AAC;
    if (std.ascii.endsWithIgnoreCase(name, ".flac")) return c.LIBMTP_FILETYPE_FLAC;
    return c.LIBMTP_FILETYPE_UNKNOWN;
}

fn isAudioFile(name: []const u8) bool {
    return guessFileType(name) != c.LIBMTP_FILETYPE_UNKNOWN;
}

fn normalizePlaylistFilename(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    if (std.ascii.endsWithIgnoreCase(value, ".m3u8")) {
        return std.fmt.allocPrint(allocator, "{s}.M3U8", .{value[0 .. value.len - 5]});
    }
    if (std.ascii.endsWithIgnoreCase(value, ".m3u")) {
        return std.fmt.allocPrint(allocator, "{s}.M3U", .{value[0 .. value.len - 4]});
    }
    return std.fmt.allocPrint(allocator, "{s}.M3U8", .{value});
}

fn isPlaylistFile(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".m3u") or std.ascii.endsWithIgnoreCase(name, ".m3u8");
}

fn statPath(path: []const u8) !std.fs.File.Stat {
    if (std.fs.path.isAbsolute(path)) {
        const file = try std.fs.openFileAbsolute(path, .{});
        defer file.close();
        return try file.stat();
    }
    return std.fs.cwd().statFile(path);
}

fn cString(ptr: ?[*:0]const u8) []const u8 {
    return if (ptr) |s| std.mem.span(s) else "(unknown)";
}

const DeviceCacheMode = enum {
    cached,
    uncached,
};

fn withDevice(mode: DeviceCacheMode, stdout: anytype, stderr: anytype, comptime func: anytype) !void {
    try withDeviceAndArgs(mode, &.{}, stdout, stderr, func);
}

fn withDeviceAndArgs(mode: DeviceCacheMode, args: []const []const u8, stdout: anytype, stderr: anytype, comptime func: anytype) !void {
    const maybe_device = openFirstDevice(mode);
    if (maybe_device == null) {
        try stderr.writeAll("No Garmin/MTP device found.\n");
        return error.NoDevice;
    }
    const device = maybe_device.?;
    defer c.LIBMTP_Release_Device(device);
    try func(device, args, stdout, stderr);
}

fn withDeviceAndAllocArgs(
    mode: DeviceCacheMode,
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
    comptime func: anytype,
) !void {
    const maybe_device = openFirstDevice(mode);
    if (maybe_device == null) {
        try stderr.writeAll("No Garmin/MTP device found.\n");
        return error.NoDevice;
    }
    const device = maybe_device.?;
    defer c.LIBMTP_Release_Device(device);
    try func(allocator, device, args, stdout, stderr);
}

fn openFirstDevice(mode: DeviceCacheMode) ?*c.LIBMTP_mtpdevice_t {
    var raw_devices: [*c]c.LIBMTP_raw_device_t = null;
    var count: c_int = 0;

    if (c.LIBMTP_Detect_Raw_Devices(&raw_devices, &count) == c.LIBMTP_ERROR_NONE and raw_devices != null and count > 0) {
        defer c.LIBMTP_FreeMemory(raw_devices);
        return switch (mode) {
            .cached => c.LIBMTP_Open_Raw_Device(raw_devices),
            .uncached => c.LIBMTP_Open_Raw_Device_Uncached(raw_devices),
        };
    }

    if (raw_devices != null) {
        c.LIBMTP_FreeMemory(raw_devices);
    }

    return if (mode == .cached) c.LIBMTP_Get_First_Device() else null;
}

fn stderrLogHandler(level: mtp_log.Level, msg: [*:0]const u8) void {
    const prefix: []const u8 = switch (level) {
        .info => "mtp info: ",
        .err => "mtp error: ",
    };
    const slice = std.mem.span(msg);
    // Trim trailing newline from libmtp messages
    const trimmed = std.mem.trimRight(u8, slice, "\n");
    std.debug.print("{s}{s}\n", .{ prefix, trimmed });
}

test "normalize playlist filename" {
    const allocator = std.testing.allocator;

    const a = try normalizePlaylistFilename(allocator, "Run Mix");
    defer allocator.free(a);
    try std.testing.expectEqualStrings("Run Mix.M3U8", a);

    const b = try normalizePlaylistFilename(allocator, "Run Mix.m3u");
    defer allocator.free(b);
    try std.testing.expectEqualStrings("Run Mix.M3U", b);
}
