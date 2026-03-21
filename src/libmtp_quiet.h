// Compile-time redirect of libmtp's logging macros.
//
// libmtp's util.h unconditionally #defines LIBMTP_INFO and LIBMTP_ERROR to
// fprintf directly to stdout/stderr, which produces noisy output on Garmin
// devices. We can't override util.h via include paths because the C compiler
// finds it in the source directory first.
//
// This header is force-included (-include) before every libmtp C source file.
// It pulls in the real util.h (setting its #ifndef guard), then #undefs and
// replaces both macros with calls to mtp_log() — a C-callable function whose
// implementation lives in Zig (see mtp_log.zig). This lets us route all
// libmtp log output through a pluggable Zig handler at runtime.
#include <stdio.h>
#include <stdint.h>
#include <stdarg.h>
#include "config.h"
#include "util.h"

#undef LIBMTP_INFO
#undef LIBMTP_ERROR

void mtp_log(int level, const char *format, ...);

#define LIBMTP_INFO(format, args...)  mtp_log(0, format, ##args)
#define LIBMTP_ERROR(format, args...) mtp_log(1, format, ##args)
