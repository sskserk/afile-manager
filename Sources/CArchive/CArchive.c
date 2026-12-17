// CArchive.c: see include/CArchive.h.
#include "CArchive.h"
#include <locale.h>
#include <pthread.h>

static locale_t utf8_locale;
static pthread_once_t utf8_once = PTHREAD_ONCE_INIT;

static void make_utf8_locale(void) {
    utf8_locale = newlocale(LC_CTYPE_MASK, "UTF-8", NULL);
    if (!utf8_locale) utf8_locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", NULL);
}

locale_t carchive_use_utf8_locale(void) {
    pthread_once(&utf8_once, make_utf8_locale);
    if (!utf8_locale) return NULL;
    return uselocale(utf8_locale);
}

void carchive_restore_locale(locale_t previous) {
    if (previous) uselocale(previous);
}
