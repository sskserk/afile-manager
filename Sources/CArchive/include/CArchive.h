// CArchive: the C interface of the archive libraries (spec 050), for BrowserCore's archive layer only.
// The headers come from Vendor/ArchiveKit.xcframework (built by scripts/archive-libs.sh): libarchive's
// archive.h / archive_entry.h and sz.h (the LZMA SDK's 7z handler behind a small C API).
#ifndef CARCHIVE_H
#define CARCHIVE_H

#include <archive.h>
#include <archive_entry.h>
#include <sz.h>
#include <xlocale.h>

// A UTF-8 LC_CTYPE locale for the calling thread only, so libarchive (built without iconv) reads and writes
// UTF-8 names without changing the process locale. Returns the previous locale for carchive_restore_locale.
locale_t carchive_use_utf8_locale(void);
void carchive_restore_locale(locale_t previous);

#endif
