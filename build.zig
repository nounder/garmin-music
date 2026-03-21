const std = @import("std");

const libmtp_version = "1.1.23";

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const libmtp_info_logs = b.option(bool, "libmtp-info-logs", "Enable noisy libmtp LIBMTP_INFO stdout logging") orelse false;

    const libusb_dep = b.dependency("libusb", .{});
    const libmtp_dep = b.dependency("libmtp", .{});

    const generated = b.addWriteFiles();
    const libmtp_config = generated.add("libmtp/config.h", mtpConfigHeader());
    const libmtp_endian = generated.add("libmtp/gphoto2-endian.h", mtpEndianHeader());
    const libmtp_stdint = generated.add("libmtp/_stdint.h", mtpStdintHeader());
    const libmtp_util = generated.add("libmtp/util.h", mtpUtilHeader(libmtp_info_logs));
    _ = libmtp_endian;
    _ = libmtp_stdint;
    _ = libmtp_util;

    const libmtp_public_h = b.addConfigHeader(.{
        .style = .{ .autoconf_at = libmtp_dep.path("src/libmtp.h.in") },
        .include_path = "libmtp.h",
    }, .{
        .VERSION = libmtp_version,
    });

    const libusb = buildLibusb(b, libusb_dep, target, optimize);
    const libmtp = buildLibmtp(b, libmtp_dep, libusb_dep, libusb, generated, libmtp_config.dirname(), libmtp_public_h, target, optimize);

    const lib_mod = b.addModule("garmin_music", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    lib_mod.linkLibrary(libmtp);
    lib_mod.addConfigHeader(libmtp_public_h);
    lib_mod.addIncludePath(libmtp_config.dirname());
    lib_mod.addIncludePath(libusb_dep.path("libusb"));

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "garmin_music", .module = lib_mod },
        },
    });
    exe_mod.linkLibrary(libmtp);
    exe_mod.addConfigHeader(libmtp_public_h);
    exe_mod.addIncludePath(libmtp_config.dirname());
    exe_mod.addIncludePath(libusb_dep.path("libusb"));

    const exe = b.addExecutable(.{
        .name = "garmin-music",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run garmin-music");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    run_step.dependOn(&run_cmd.step);

    const lib_tests = b.addTest(.{
        .root_module = lib_mod,
    });
    const run_lib_tests = b.addRunArtifact(lib_tests);

    const exe_tests = b.addTest(.{
        .root_module = exe_mod,
    });
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_lib_tests.step);
    test_step.dependOn(&run_exe_tests.step);
}

fn buildLibusb(
    b: *std.Build,
    dep: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    const lib = b.addLibrary(.{
        .name = "usb-1.0",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    lib.addIncludePath(dep.path("Xcode"));
    lib.addIncludePath(dep.path("libusb"));

    lib.addCSourceFiles(.{
        .root = dep.path("libusb"),
        .files = &.{
            "core.c",
            "descriptor.c",
            "hotplug.c",
            "io.c",
            "strerror.c",
            "sync.c",
        },
        .flags = &.{
            "-fvisibility=hidden",
        },
    });
    lib.addCSourceFiles(.{
        .root = dep.path("libusb/os"),
        .files = &.{
            "events_posix.c",
            "threads_posix.c",
            "darwin_usb.c",
        },
        .flags = &.{
            "-fvisibility=hidden",
        },
    });

    lib.root_module.linkFramework("CoreFoundation", .{});
    lib.root_module.linkFramework("IOKit", .{});
    lib.root_module.linkFramework("Security", .{});

    return lib;
}

fn buildLibmtp(
    b: *std.Build,
    mtp_dep: *std.Build.Dependency,
    libusb_dep: *std.Build.Dependency,
    libusb: *std.Build.Step.Compile,
    generated: *std.Build.Step.WriteFile,
    generated_include_dir: std.Build.LazyPath,
    public_header: *std.Build.Step.ConfigHeader,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    _ = generated;

    const lib = b.addLibrary(.{
        .name = "mtp",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    lib.addIncludePath(generated_include_dir);
    lib.addIncludePath(mtp_dep.path("src"));
    lib.addIncludePath(libusb_dep.path("libusb"));
    lib.addConfigHeader(public_header);
    lib.linkLibrary(libusb);
    lib.root_module.linkSystemLibrary("iconv", .{});

    lib.addCSourceFiles(.{
        .root = mtp_dep.path("src"),
        .files = &.{
            "libmtp.c",
            "unicode.c",
            "util.c",
            "playlist-spl.c",
            "ptp.c",
            "libusb1-glue.c",
        },
    });

    return lib;
}

fn mtpConfigHeader() []const u8 {
    return
        \\#ifndef LIBMTP_CONFIG_H
        \\#define LIBMTP_CONFIG_H
        \\
        \\#define PACKAGE "libmtp"
        \\#define VERSION "1.1.23"
        \\#define LIBMTP_VERSION_STRING "1.1.23"
        \\#define HAVE_ICONV 1
        \\#define HAVE_LANGINFO_H 1
        \\#define HAVE_LIBUSB1 1
        \\#define HAVE_LIMITS_H 1
        \\#define HAVE_MKSTEMP 1
        \\#define HAVE_STRNDUP 1
        \\#define HAVE_SYS_UIO_H 1
        \\#define HAVE_UNISTD_H 1
        \\#define USE_DARWIN 1
        \\
        \\#endif
        \\
    ;
}

fn mtpStdintHeader() []const u8 {
    return
        \\#ifndef LIBMTP_GENERATED_STDINT_H
        \\#define LIBMTP_GENERATED_STDINT_H
        \\#include <stdint.h>
        \\#endif
        \\
    ;
}

fn mtpEndianHeader() []const u8 {
    return
        \\#ifndef GPHOTO2_ENDIAN_H
        \\#define GPHOTO2_ENDIAN_H
        \\
        \\#include <stdint.h>
        \\#include <string.h>
        \\
        \\#if defined(__APPLE__)
        \\#include <libkern/OSByteOrder.h>
        \\#define htole16(x) OSSwapHostToLittleInt16((uint16_t)(x))
        \\#define htole32(x) OSSwapHostToLittleInt32((uint32_t)(x))
        \\#define htole64(x) OSSwapHostToLittleInt64((uint64_t)(x))
        \\#define le16toh(x) OSSwapLittleToHostInt16((uint16_t)(x))
        \\#define le32toh(x) OSSwapLittleToHostInt32((uint32_t)(x))
        \\#define le64toh(x) OSSwapLittleToHostInt64((uint64_t)(x))
        \\#define htobe16(x) OSSwapHostToBigInt16((uint16_t)(x))
        \\#define htobe32(x) OSSwapHostToBigInt32((uint32_t)(x))
        \\#define htobe64(x) OSSwapHostToBigInt64((uint64_t)(x))
        \\#define be16toh(x) OSSwapBigToHostInt16((uint16_t)(x))
        \\#define be32toh(x) OSSwapBigToHostInt32((uint32_t)(x))
        \\#define be64toh(x) OSSwapBigToHostInt64((uint64_t)(x))
        \\#endif
        \\
        \\/* libmtp's original macros use direct pointer casts here. In the Zig-built
        \\ * standalone build that can trap on misaligned packet buffers, so we force
        \\ * byte-safe loads/stores through memcpy instead. */
        \\static inline void htole16a(void *a, uint16_t x) { uint16_t v = htole16(x); memcpy(a, &v, sizeof(v)); }
        \\static inline void htole32a(void *a, uint32_t x) { uint32_t v = htole32(x); memcpy(a, &v, sizeof(v)); }
        \\static inline void htole64a(void *a, uint64_t x) { uint64_t v = htole64(x); memcpy(a, &v, sizeof(v)); }
        \\static inline void htobe16a(void *a, uint16_t x) { uint16_t v = htobe16(x); memcpy(a, &v, sizeof(v)); }
        \\static inline void htobe32a(void *a, uint32_t x) { uint32_t v = htobe32(x); memcpy(a, &v, sizeof(v)); }
        \\static inline void htobe64a(void *a, uint64_t x) { uint64_t v = htobe64(x); memcpy(a, &v, sizeof(v)); }
        \\static inline uint16_t le16atoh(const void *a) { uint16_t v; memcpy(&v, a, sizeof(v)); return le16toh(v); }
        \\static inline uint32_t le32atoh(const void *a) { uint32_t v; memcpy(&v, a, sizeof(v)); return le32toh(v); }
        \\static inline uint64_t le64atoh(const void *a) { uint64_t v; memcpy(&v, a, sizeof(v)); return le64toh(v); }
        \\static inline uint16_t be16atoh(const void *a) { uint16_t v; memcpy(&v, a, sizeof(v)); return be16toh(v); }
        \\static inline uint32_t be32atoh(const void *a) { uint32_t v; memcpy(&v, a, sizeof(v)); return be32toh(v); }
        \\static inline uint64_t be64atoh(const void *a) { uint64_t v; memcpy(&v, a, sizeof(v)); return be64toh(v); }
        \\
        \\#endif
        \\
    ;
}

fn mtpUtilHeader(enable_info_logs: bool) []const u8 {
    if (enable_info_logs) {
        return
            \\#ifndef __MTP__UTIL__H
            \\#define __MTP__UTIL__H
            \\#include "config.h"
            \\
            \\void data_dump(FILE *f, void *buf, uint32_t nbytes);
            \\void data_dump_ascii(FILE *f, void *buf, uint32_t n, uint32_t dump_boundry);
            \\#ifndef HAVE_STRNDUP
            \\char *strndup(const char *s, size_t n);
            \\#endif
            \\void device_unknown(const int dev_number, const int id_vendor, const int id_product);
            \\
            \\#define LIBMTP_INFO(format, args...) \
            \\  do { \
            \\    if (LIBMTP_debug != 0) \
            \\      fprintf(stdout, "LIBMTP %s[%d]: " format, __FUNCTION__, __LINE__, ##args); \
            \\    else \
            \\      fprintf(stdout, format, ##args); \
            \\  } while (0)
            \\
            \\#define LIBMTP_ERROR(format, args...) \
            \\  do { \
            \\    if (LIBMTP_debug != 0) \
            \\      fprintf(stderr, "LIBMTP %s[%d]: " format, __FUNCTION__, __LINE__, ##args); \
            \\    else \
            \\      fprintf(stderr, format, ##args); \
            \\  } while (0)
            \\
            \\#endif
            \\
        ;
    }

    return
        \\#ifndef __MTP__UTIL__H
        \\#define __MTP__UTIL__H
        \\#include "config.h"
        \\
        \\void data_dump(FILE *f, void *buf, uint32_t nbytes);
        \\void data_dump_ascii(FILE *f, void *buf, uint32_t n, uint32_t dump_boundry);
        \\#ifndef HAVE_STRNDUP
        \\char *strndup(const char *s, size_t n);
        \\#endif
        \\void device_unknown(const int dev_number, const int id_vendor, const int id_product);
        \\
        \\/* Upstream libmtp routes LIBMTP_INFO directly to stdout even with debug
        \\ * level 0, which makes normal CLI use noisy on Garmin devices. Keep error
        \\ * logging intact and make info logging opt-in via -Dlibmtp-info-logs=true. */
        \\#define LIBMTP_INFO(format, args...) \
        \\  do { \
        \\  } while (0)
        \\
        \\#define LIBMTP_ERROR(format, args...) \
        \\  do { \
        \\    if (LIBMTP_debug != 0) \
        \\      fprintf(stderr, "LIBMTP %s[%d]: " format, __FUNCTION__, __LINE__, ##args); \
        \\    else \
        \\      fprintf(stderr, format, ##args); \
        \\  } while (0)
        \\
        \\#endif
        \\
    ;
}
