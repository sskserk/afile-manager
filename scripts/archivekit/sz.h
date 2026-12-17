/* sz.h: a small C API over the LZMA SDK's 7z handler (spec 050, T003 / T014).
 *
 * Part of FileManager's ArchiveKit (built by scripts/archive-libs.sh into Vendor/ArchiveKit.xcframework).
 * The LZMA SDK is public domain; this file is the app's own code.
 *
 * Rules (constitution 6.0.0, Principle III "Archive passwords"):
 *   - Passwords reach this code only through sz_callbacks.password, in memory. The buffer the caller fills is
 *     wiped here after use. Nothing is written to a file, an argument, the environment or a log.
 *   - No helper program is started; everything runs in the caller's process and thread (the LZMA2 encoder may
 *     use a few worker threads while a job runs; none outlive the call).
 */
#ifndef SZ_H
#define SZ_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Result codes. (SZ_OK itself is a macro of the LZMA SDK, hence SZ_SUCCESS.) */
enum {
    SZ_SUCCESS = 0,
    SZ_ERR_OPEN = 1,          /* a file couldn't be opened or created */
    SZ_ERR_NOT_ARCHIVE = 2,   /* not a 7z archive */
    SZ_ERR_PASSWORD = 3,      /* a password is needed, or the one given is wrong */
    SZ_ERR_STOPPED = 4,       /* the progress callback asked to stop, or the password sheet was cancelled */
    SZ_ERR_DATA = 5,          /* damaged data */
    SZ_ERR_CRC = 6,           /* checksum mismatch */
    SZ_ERR_UNSUPPORTED = 7,   /* a method the SDK doesn't have (for example Deflate or BZip2 inside 7z) */
    SZ_ERR_IO = 8,            /* read or write error */
    SZ_ERR_MEMORY = 9,
    SZ_ERR_HEADERS = 10,      /* damaged headers */
    SZ_ERR_UNEXPECTED_END = 11,
    SZ_ERR_ARGUMENT = 12,
    SZ_ERR_OTHER = 13
};

typedef struct sz_callbacks {
    void *ctx;
    /* Fill buf with the UTF-8 password (NUL-terminated, at most cap - 1 bytes) and return 1, or return 0 to cancel.
       May be NULL: then a password, when needed, is an SZ_ERR_PASSWORD. buf is wiped after use. */
    int (*password)(void *ctx, char *buf, size_t cap);
    /* Bytes done of total (total 0 when unknown). Return non-zero to stop. May be NULL. */
    int (*progress)(void *ctx, uint64_t done, uint64_t total);
} sz_callbacks;

typedef struct sz_archive sz_archive;

/* Opens a 7z archive. `volumes` are the parts in order (one path for a normal archive, .7z.001, .7z.002... for a
   split one). The password callback is asked when the names are hidden (encrypted headers). */
int sz_open(const char *const *volumes, uint32_t volume_count, const sz_callbacks *callbacks, sz_archive **out);
void sz_close(sz_archive *archive);

/* 1 when opening needed a password (the names are hidden), else 0. */
int sz_names_hidden(const sz_archive *archive);
/* 1 when the archive is solid. */
int sz_is_solid(const sz_archive *archive);
uint32_t sz_count(const sz_archive *archive);

typedef struct sz_item {
    const char *path;      /* UTF-8, '/'-separated; valid until the next sz_item_info call or sz_close */
    uint64_t size;
    uint64_t packed;       /* 0 when unknown (solid blocks report it on the block's first item only) */
    int64_t mtime_sec;     /* since 1970 */
    int32_t mtime_nsec;
    uint32_t posix_mode;   /* 0 when not recorded */
    uint8_t is_dir;
    uint8_t encrypted;
    uint8_t has_mtime;
    uint8_t is_anti;
} sz_item;

int sz_item_info(sz_archive *archive, uint32_t index, sz_item *out);

typedef struct sz_sink {
    void *ctx;
    /* Before each item. Return 1 to receive its data, 0 to skip it (not called in test mode). */
    int (*begin)(void *ctx, uint32_t index);
    /* The item's data, in order. Return non-zero to stop. */
    int (*data)(void *ctx, uint32_t index, const void *bytes, size_t length);
    /* After each item (also in test mode): result is SZ_SUCCESS or an SZ_ERR_* code. */
    void (*end)(void *ctx, uint32_t index, int result);
} sz_sink;

/* Extracts (test_only = 0) or checks (test_only = 1) the given items; indices NULL = every item. Damaged items
   don't stop the rest: each one's result goes to sink->end. Returns SZ_SUCCESS, SZ_ERR_STOPPED or a fatal error. */
int sz_extract(sz_archive *archive, const uint32_t *indices, uint32_t count, int test_only,
               const sz_callbacks *callbacks, const sz_sink *sink);

enum {
    SZ_NEW_FILE = 0,   /* data from `source` (a file on disk) */
    SZ_NEW_DIR = 1,
    SZ_NEW_LINK = 2,   /* a symbolic link: `link_target` is stored as its data, posix_mode carries S_IFLNK */
    SZ_KEEP = 3        /* item `old_index` of the archive being changed, under `path` (a rename when it differs) */
};

typedef struct sz_new_item {
    int kind;
    const char *path;          /* UTF-8 name inside the archive */
    const char *source;        /* SZ_NEW_FILE */
    const char *link_target;   /* SZ_NEW_LINK */
    uint32_t old_index;        /* SZ_KEEP */
    uint64_t size;             /* SZ_NEW_FILE */
    int64_t mtime_sec;
    int32_t mtime_nsec;
    uint32_t posix_mode;       /* with the file type bits */
} sz_new_item;

enum { SZ_METHOD_LZMA2 = 0, SZ_METHOD_PPMD = 1 };

typedef struct sz_options {
    int level;               /* 0 (store) ... 9 */
    int method;              /* SZ_METHOD_* */
    int solid;               /* 1 = one solid block, 0 = each file on its own */
    int hide_names;          /* 1 = encrypt the headers too (needs a password) */
    int threads;             /* 0 = the SDK's default */
    uint64_t volume_size;    /* 0 = one file at out_path; else out_path.001, .002 ... of this many bytes */
    int has_password;        /* 1 = ask callbacks->password for the new archive's password */
} sz_options;

/* Writes a new 7z archive at out_path from `items`. `old` (may be NULL) is the archive SZ_KEEP items come from;
   it must stay open until this returns, and out_path must not be one of its files. The old archive's password
   (if any) is used to re-read kept items when a solid block must be repacked. On any error or stop the files
   written so far are removed. */
int sz_write(sz_archive *old, const char *out_path, const sz_new_item *items, uint32_t count,
             const sz_options *options, const sz_callbacks *callbacks);

/* A short English description of a result code, for logs of the tests only (never shown with a password). */
const char *sz_result_name(int result);

/* Spec 052 FR-005: the 7z AES code keeps the last 32 passwords it was given, with their derived keys, in a cache of
   its own for the life of the process. This pushes them all out (each is wiped as it goes) with 32 placeholder
   entries that cost no key derivation. Call it when the app forgets a password (its archive's last tab closed). */
void sz_forget_keys(void);

#ifdef __cplusplus
}
#endif

#endif /* SZ_H */
