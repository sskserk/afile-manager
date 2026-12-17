// sz.cpp: the C API of sz.h over the LZMA SDK's 7z handler (spec 050, T003 / T014).
//
// Built by scripts/archive-libs.sh against the LZMA SDK 25.01 (public domain) and linked into the app's own
// binary. Everything runs in-process: no helper program, no files other than the archive and the items.
// Passwords are taken from the caller's callback into a stack buffer, converted, handed to the SDK and wiped.

#include <atomic>
#include "StdAfx.h"

#include <algorithm>
#include <vector>

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "Common/MyWindows.h"
#include "Common/MyInitGuid.h"

#include "Common/MyCom.h"
#include "Common/MyString.h"
#include "Common/MyVector.h"
#include "Common/UTFConvert.h"
#include "Windows/PropVariant.h"
#include "7zip/IPassword.h"
#include "7zip/IStream.h"
#include "7zip/Archive/IArchive.h"
#include "7zip/Archive/7z/7zHandler.h"
#include "7zip/Crypto/7zAes.h"

#include "sz.h"

using namespace NWindows;

namespace {

const UInt32 kAttribDir = 0x10;
const UInt32 kAttribUnixExtension = 0x8000;
const size_t kPasswordCap = 1024;

int ResultFromHRESULT(HRESULT hr)
{
    switch (hr) {
    case S_OK: return SZ_SUCCESS;
    case E_ABORT: return SZ_ERR_STOPPED;
    case E_OUTOFMEMORY: return SZ_ERR_MEMORY;
    case E_INVALIDARG: return SZ_ERR_ARGUMENT;
    case S_FALSE: return SZ_ERR_NOT_ARCHIVE;
    case E_NOTIMPL: return SZ_ERR_UNSUPPORTED;
    default: break;
    }
    if (((UInt32)hr & 0xFFFF0000u) == 0x80070000u) return SZ_ERR_IO; // HRESULT_FROM_WIN32(errno)
    return SZ_ERR_OTHER;
}

int ResultFromOperation(Int32 op)
{
    using namespace NArchive::NExtract::NOperationResult;
    switch (op) {
    case kOK: return SZ_SUCCESS;
    case kUnsupportedMethod: return SZ_ERR_UNSUPPORTED;
    case kDataError: return SZ_ERR_DATA;
    case kCRCError: return SZ_ERR_CRC;
    case kUnavailable: return SZ_ERR_DATA;
    case kUnexpectedEnd: return SZ_ERR_UNEXPECTED_END;
    case kDataAfterEnd: return SZ_SUCCESS;
    case kIsNotArc: return SZ_ERR_NOT_ARCHIVE;
    case kHeadersError: return SZ_ERR_HEADERS;
    case kWrongPassword: return SZ_ERR_PASSWORD;
    default: return SZ_ERR_OTHER;
    }
}

void WipeBytes(void *p, size_t n)
{
    volatile unsigned char *v = (volatile unsigned char *)p;
    while (n--) *v++ = 0;
}

// Asks the caller for a password. Returns S_OK with *out set, or E_ABORT when there's no callback or it cancels.
HRESULT AskPassword(const sz_callbacks *cb, UString &out, bool *asked)
{
    if (asked) *asked = true;
    if (!cb || !cb->password) return E_ABORT;
    char buf[kPasswordCap];
    memset(buf, 0, sizeof(buf));
    const int given = cb->password(cb->ctx, buf, sizeof(buf));
    buf[sizeof(buf) - 1] = 0;
    HRESULT hr = E_ABORT;
    if (given) {
        AString utf8(buf);
        out.Wipe_and_Empty();
        ConvertUTF8ToUnicode(utf8, out);
        utf8.Wipe_and_Empty();
        hr = S_OK;
    }
    WipeBytes(buf, sizeof(buf));
    return hr;
}

HRESULT ProgressStop(const sz_callbacks *cb, UInt64 done, UInt64 total)
{
    if (cb && cb->progress && cb->progress(cb->ctx, done, total)) return E_ABORT;
    return S_OK;
}

void SetTimeProp(NCOM::CPropVariant &prop, int64_t sec, int32_t nsec)
{
    // FILETIME: 100 ns ticks since 1601-01-01.
    const UInt64 kEpochDelta = 116444736000000000ULL;
    const Int64 ticks = (Int64)sec * 10000000 + nsec / 100;
    const UInt64 ft64 = (UInt64)(ticks + (Int64)kEpochDelta);
    FILETIME ft;
    ft.dwLowDateTime = (DWORD)ft64;
    ft.dwHighDateTime = (DWORD)(ft64 >> 32);
    prop = ft;
}

// ---------------------------------------------------------------------------------------------------------
// Volumes: one or several files seen as one stream (split 7z: name.7z.001, .002 ...).

class CVolumes
{
public:
    CRecordVector<int> Fds;
    CRecordVector<UInt64> Sizes;
    AString BasePath;       // for output: the archive path; volume k is BasePath.00k when VolumeSize != 0
    UInt64 VolumeSize;      // output only; 0 = one file
    bool Writable;

    CVolumes(): VolumeSize(0), Writable(false) {}
    ~CVolumes() { CloseAll(); }

    void CloseAll()
    {
        for (unsigned i = 0; i < Fds.Size(); i++)
            if (Fds[i] >= 0) ::close(Fds[i]);
        Fds.Clear();
        Sizes.Clear();
    }

    AString VolumePath(unsigned k) const
    {
        if (VolumeSize == 0) return BasePath;
        char suffix[16];
        snprintf(suffix, sizeof(suffix), ".%03u", k + 1);
        AString s = BasePath;
        s += suffix;
        return s;
    }

    // Output: opens (creating) volume k.
    HRESULT EnsureVolume(unsigned k)
    {
        while (Fds.Size() <= k) {
            const AString path = VolumePath(Fds.Size());
            const int fd = ::open(path.Ptr(), O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
            if (fd < 0) return HRESULT_FROM_WIN32(errno);
            Fds.Add(fd);
            Sizes.Add(0);
        }
        return S_OK;
    }

    void RemoveAll()
    {
        const unsigned n = Fds.Size();
        CloseAll();
        for (unsigned k = 0; k < n; k++) ::unlink(VolumePath(k).Ptr());
    }

    UInt64 Total() const
    {
        UInt64 t = 0;
        for (unsigned i = 0; i < Sizes.Size(); i++) t += Sizes[i];
        return t;
    }

    HRESULT ReadAt(UInt64 pos, void *data, UInt32 size, UInt32 *processed)
    {
        *processed = 0;
        UInt64 start = 0;
        for (unsigned i = 0; i < Fds.Size() && size > 0; i++) {
            const UInt64 end = start + Sizes[i];
            if (pos < end) {
                const UInt64 off = pos - start;
                UInt64 can = end - pos;
                if (can > size) can = size;
                const ssize_t got = ::pread(Fds[i], data, (size_t)can, (off_t)off);
                if (got < 0) return HRESULT_FROM_WIN32(errno);
                *processed = (UInt32)got;
                return S_OK;
            }
            start = end;
        }
        return S_OK;
    }

    HRESULT WriteAt(UInt64 pos, const void *data, UInt32 size, UInt32 *processed)
    {
        *processed = 0;
        if (size == 0) return S_OK;
        unsigned k = 0;
        UInt64 off = pos;
        UInt32 can = size;
        if (VolumeSize != 0) {
            k = (unsigned)(pos / VolumeSize);
            off = pos % VolumeSize;
            const UInt64 room = VolumeSize - off;
            if (can > room) can = (UInt32)room;
        }
        RINOK(EnsureVolume(k))
        const ssize_t put = ::pwrite(Fds[k], data, can, (off_t)off);
        if (put < 0) return HRESULT_FROM_WIN32(errno);
        if (off + (UInt64)put > Sizes[k]) Sizes[k] = off + (UInt64)put;
        *processed = (UInt32)put;
        return S_OK;
    }

    HRESULT Truncate(UInt64 size)
    {
        for (unsigned k = 0; k < Fds.Size(); k++) {
            UInt64 start = VolumeSize == 0 ? 0 : (UInt64)k * VolumeSize;
            UInt64 keep = size > start ? size - start : 0;
            if (VolumeSize != 0 && keep > VolumeSize) keep = VolumeSize;
            if (keep < Sizes[k]) {
                if (::ftruncate(Fds[k], (off_t)keep) != 0) return HRESULT_FROM_WIN32(errno);
                Sizes[k] = keep;
            }
        }
        return S_OK;
    }
};

Z7_CLASS_IMP_COM_1(CVolumeInStream, IInStream)
    Z7_IFACE_COM7_IMP(ISequentialInStream)
public:
    CVolumes *Volumes;
    UInt64 Pos;
    CVolumeInStream(): Volumes(NULL), Pos(0) {}
};

Z7_COM7F_IMF(CVolumeInStream::Read(void *data, UInt32 size, UInt32 *processedSize))
{
    UInt32 got = 0;
    const HRESULT hr = Volumes->ReadAt(Pos, data, size, &got);
    Pos += got;
    if (processedSize) *processedSize = got;
    return hr;
}

Z7_COM7F_IMF(CVolumeInStream::Seek(Int64 offset, UInt32 seekOrigin, UInt64 *newPosition))
{
    Int64 base = 0;
    switch (seekOrigin) {
    case STREAM_SEEK_SET: base = 0; break;
    case STREAM_SEEK_CUR: base = (Int64)Pos; break;
    case STREAM_SEEK_END: base = (Int64)Volumes->Total(); break;
    default: return STG_E_INVALIDFUNCTION;
    }
    const Int64 p = base + offset;
    if (p < 0) return HRESULT_WIN32_ERROR_NEGATIVE_SEEK;
    Pos = (UInt64)p;
    if (newPosition) *newPosition = Pos;
    return S_OK;
}

Z7_CLASS_IMP_COM_1(CVolumeOutStream, IOutStream)
    Z7_IFACE_COM7_IMP(ISequentialOutStream)
public:
    CVolumes *Volumes;
    UInt64 Pos;
    CVolumeOutStream(): Volumes(NULL), Pos(0) {}
};

Z7_COM7F_IMF(CVolumeOutStream::Write(const void *data, UInt32 size, UInt32 *processedSize))
{
    UInt32 done = 0;
    HRESULT hr = S_OK;
    while (done < size) {
        UInt32 put = 0;
        hr = Volumes->WriteAt(Pos, (const Byte *)data + done, size - done, &put);
        if (hr != S_OK || put == 0) break;
        Pos += put;
        done += put;
    }
    if (processedSize) *processedSize = done;
    if (hr == S_OK && done < size) hr = E_FAIL;
    return hr;
}

Z7_COM7F_IMF(CVolumeOutStream::Seek(Int64 offset, UInt32 seekOrigin, UInt64 *newPosition))
{
    Int64 base = 0;
    switch (seekOrigin) {
    case STREAM_SEEK_SET: base = 0; break;
    case STREAM_SEEK_CUR: base = (Int64)Pos; break;
    case STREAM_SEEK_END: base = (Int64)Volumes->Total(); break;
    default: return STG_E_INVALIDFUNCTION;
    }
    const Int64 p = base + offset;
    if (p < 0) return HRESULT_WIN32_ERROR_NEGATIVE_SEEK;
    Pos = (UInt64)p;
    if (newPosition) *newPosition = Pos;
    return S_OK;
}

Z7_COM7F_IMF(CVolumeOutStream::SetSize(UInt64 newSize))
{
    return Volumes->Truncate(newSize);
}

// A file on disk, read once from the start (an item to archive).
Z7_CLASS_IMP_COM_1(CFdInStream, ISequentialInStream)
public:
    int Fd;
    const sz_callbacks *Callbacks;
    CFdInStream(): Fd(-1), Callbacks(NULL) {}
    ~CFdInStream() { if (Fd >= 0) ::close(Fd); }
};

Z7_COM7F_IMF(CFdInStream::Read(void *data, UInt32 size, UInt32 *processedSize))
{
    if (processedSize) *processedSize = 0;
    for (;;) {
        const ssize_t got = ::read(Fd, data, size);
        if (got < 0 && errno == EINTR) continue;
        if (got < 0) return HRESULT_FROM_WIN32(errno);
        if (processedSize) *processedSize = (UInt32)got;
        return S_OK;
    }
}

// Bytes in memory (a link's target).
Z7_CLASS_IMP_COM_1(CBufInStream, ISequentialInStream)
public:
    AString Data;
    unsigned Pos;
    CBufInStream(): Pos(0) {}
};

Z7_COM7F_IMF(CBufInStream::Read(void *data, UInt32 size, UInt32 *processedSize))
{
    UInt32 n = Data.Len() - Pos;
    if (n > size) n = size;
    memcpy(data, Data.Ptr() + Pos, n);
    Pos += n;
    if (processedSize) *processedSize = n;
    return S_OK;
}

} // namespace

// ---------------------------------------------------------------------------------------------------------

struct sz_archive
{
    CVolumes Volumes;
    CMyComPtr<IInArchive> Archive;
    NArchive::N7z::CHandler *Handler;
    UString Password; // wiped in the destructor
    bool PasswordDefined;
    bool NamesHidden;
    AString PathBuffer;

    sz_archive(): Handler(NULL), PasswordDefined(false), NamesHidden(false) {}
    ~sz_archive()
    {
        if (Archive) Archive->Close();
        Archive.Release();
        Password.Wipe_and_Empty();
    }
};

namespace {

class COpenCallback Z7_final:
    public IArchiveOpenCallback,
    public ICryptoGetTextPassword,
    public CMyUnknownImp
{
    Z7_IFACES_IMP_UNK_2(IArchiveOpenCallback, ICryptoGetTextPassword)
public:
    sz_archive *Arc;
    const sz_callbacks *Callbacks;
    bool Asked;
    COpenCallback(): Arc(NULL), Callbacks(NULL), Asked(false) {}
};

Z7_COM7F_IMF(COpenCallback::SetTotal(const UInt64 *, const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(COpenCallback::SetCompleted(const UInt64 *, const UInt64 *bytes))
{
    return ProgressStop(Callbacks, bytes ? *bytes : 0, 0);
}

Z7_COM7F_IMF(COpenCallback::CryptoGetTextPassword(BSTR *password))
{
    Asked = true;
    if (!Arc->PasswordDefined) {
        RINOK(AskPassword(Callbacks, Arc->Password, NULL))
        Arc->PasswordDefined = true;
    }
    return StringToBstr(Arc->Password, password);
}

class COutSink Z7_final:
    public ISequentialOutStream,
    public CMyUnknownImp
{
    Z7_IFACES_IMP_UNK_1(ISequentialOutStream)
public:
    const sz_sink *Sink;
    UInt32 Index;
    COutSink(): Sink(NULL), Index(0) {}
};

Z7_COM7F_IMF(COutSink::Write(const void *data, UInt32 size, UInt32 *processedSize))
{
    if (processedSize) *processedSize = size;
    if (Sink->data && Sink->data(Sink->ctx, Index, data, size)) return E_ABORT;
    return S_OK;
}

class CExtractCallback Z7_final:
    public IArchiveExtractCallback,
    public ICryptoGetTextPassword,
    public CMyUnknownImp
{
    Z7_IFACES_IMP_UNK_2(IArchiveExtractCallback, ICryptoGetTextPassword)
    Z7_IFACE_COM7_IMP(IProgress)
public:
    sz_archive *Arc;
    const sz_callbacks *Callbacks;
    const sz_sink *Sink;
    UInt64 Total;
    UInt32 Current;
    bool HaveCurrent;
    bool Asked;
    CExtractCallback(): Arc(NULL), Callbacks(NULL), Sink(NULL), Total(0), Current(0), HaveCurrent(false),
        Asked(false) {}
};

Z7_COM7F_IMF(CExtractCallback::SetTotal(UInt64 size)) { Total = size; return S_OK; }
Z7_COM7F_IMF(CExtractCallback::SetCompleted(const UInt64 *completeValue))
{
    return ProgressStop(Callbacks, completeValue ? *completeValue : 0, Total);
}

Z7_COM7F_IMF(CExtractCallback::GetStream(UInt32 index, ISequentialOutStream **outStream, Int32 askExtractMode))
{
    *outStream = NULL;
    Current = index;
    HaveCurrent = true;
    if (askExtractMode != NArchive::NExtract::NAskMode::kExtract) return S_OK;
    if (Sink && Sink->begin && !Sink->begin(Sink->ctx, index)) return S_OK;
    COutSink *spec = new COutSink;
    CMyComPtr<ISequentialOutStream> loc(spec);
    spec->Sink = Sink;
    spec->Index = index;
    *outStream = loc.Detach();
    return S_OK;
}

Z7_COM7F_IMF(CExtractCallback::PrepareOperation(Int32)) { return S_OK; }

Z7_COM7F_IMF(CExtractCallback::SetOperationResult(Int32 opRes))
{
    if (HaveCurrent && Sink && Sink->end) {
        int r = ResultFromOperation(opRes);
        // A wrong password shows as damaged data or a bad checksum in an encrypted item.
        if (r == SZ_ERR_DATA || r == SZ_ERR_CRC) {
            NCOM::CPropVariant prop;
            if (Arc->Archive->GetProperty(Current, kpidEncrypted, &prop) == S_OK && prop.vt == VT_BOOL &&
                prop.boolVal != VARIANT_FALSE)
                r = SZ_ERR_PASSWORD;
        }
        Sink->end(Sink->ctx, Current, r);
    }
    HaveCurrent = false;
    return S_OK;
}

Z7_COM7F_IMF(CExtractCallback::CryptoGetTextPassword(BSTR *password))
{
    Asked = true;
    if (!Arc->PasswordDefined) {
        RINOK(AskPassword(Callbacks, Arc->Password, NULL))
        Arc->PasswordDefined = true;
    }
    return StringToBstr(Arc->Password, password);
}

class CUpdateCallback Z7_final:
    public IArchiveUpdateCallback,
    public ICryptoGetTextPassword2,
    public ICryptoGetTextPassword,
    public CMyUnknownImp
{
    Z7_IFACES_IMP_UNK_3(IArchiveUpdateCallback, ICryptoGetTextPassword2, ICryptoGetTextPassword)
    Z7_IFACE_COM7_IMP(IProgress)
public:
    sz_archive *Old;
    const sz_new_item *Items;
    UInt32 Count;
    const sz_options *Options;
    const sz_callbacks *Callbacks;
    UInt64 Total;
    int FailedOpen;
    CUpdateCallback(): Old(NULL), Items(NULL), Count(0), Options(NULL), Callbacks(NULL), Total(0), FailedOpen(0) {}
};

Z7_COM7F_IMF(CUpdateCallback::SetTotal(UInt64 size)) { Total = size; return S_OK; }
Z7_COM7F_IMF(CUpdateCallback::SetCompleted(const UInt64 *completeValue))
{
    return ProgressStop(Callbacks, completeValue ? *completeValue : 0, Total);
}

Z7_COM7F_IMF(CUpdateCallback::GetUpdateItemInfo(UInt32 index, Int32 *newData, Int32 *newProps, UInt32 *indexInArchive))
{
    const sz_new_item &it = Items[index];
    const bool keep = it.kind == SZ_KEEP;
    if (newData) *newData = BoolToInt(!keep);
    if (newProps) *newProps = BoolToInt(true);
    if (indexInArchive) *indexInArchive = keep ? it.old_index : (UInt32)(Int32)-1;
    return S_OK;
}

Z7_COM7F_IMF(CUpdateCallback::GetProperty(UInt32 index, PROPID propID, PROPVARIANT *value))
{
    const sz_new_item &it = Items[index];
    NCOM::CPropVariant prop;
    if (propID == kpidIsAnti) {
        prop = false;
        prop.Detach(value);
        return S_OK;
    }
    if (propID == kpidPath) {
        UString path;
        ConvertUTF8ToUnicode(AString(it.path), path);
        prop = path;
        prop.Detach(value);
        return S_OK;
    }
    if (it.kind == SZ_KEEP) {
        if (!Old) return E_INVALIDARG;
        return Old->Archive->GetProperty(it.old_index, propID, value);
    }
    switch (propID) {
    case kpidIsDir: prop = (it.kind == SZ_NEW_DIR); break;
    case kpidSize:
        if (it.kind == SZ_NEW_FILE) prop = (UInt64)it.size;
        else if (it.kind == SZ_NEW_LINK) prop = (UInt64)strlen(it.link_target ? it.link_target : "");
        else prop = (UInt64)0;
        break;
    case kpidMTime: SetTimeProp(prop, it.mtime_sec, it.mtime_nsec); break;
    case kpidAttrib: {
        UInt32 a = kAttribUnixExtension | ((it.posix_mode & 0xFFFF) << 16);
        if (it.kind == SZ_NEW_DIR) a |= kAttribDir;
        prop = a;
        break;
    }
    case kpidPosixAttrib: prop = (UInt32)it.posix_mode; break;
    default: break;
    }
    prop.Detach(value);
    return S_OK;
}

Z7_COM7F_IMF(CUpdateCallback::GetStream(UInt32 index, ISequentialInStream **inStream))
{
    *inStream = NULL;
    const sz_new_item &it = Items[index];
    if (it.kind == SZ_NEW_FILE) {
        const int fd = ::open(it.source, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0) { FailedOpen++; return HRESULT_FROM_WIN32(errno); }
        CFdInStream *spec = new CFdInStream;
        CMyComPtr<ISequentialInStream> loc(spec);
        spec->Fd = fd;
        *inStream = loc.Detach();
    } else if (it.kind == SZ_NEW_LINK) {
        CBufInStream *spec = new CBufInStream;
        CMyComPtr<ISequentialInStream> loc(spec);
        spec->Data = it.link_target ? it.link_target : "";
        *inStream = loc.Detach();
    }
    return S_OK;
}

Z7_COM7F_IMF(CUpdateCallback::SetOperationResult(Int32)) { return S_OK; }

Z7_COM7F_IMF(CUpdateCallback::CryptoGetTextPassword2(Int32 *passwordIsDefined, BSTR *password))
{
    *passwordIsDefined = BoolToInt(false);
    if (!Options->has_password) return StringToBstr(L"", password);
    UString pw;
    const HRESULT asked = AskPassword(Callbacks, pw, NULL);
    if (asked != S_OK) return asked;
    *passwordIsDefined = BoolToInt(true);
    const HRESULT hr = StringToBstr(pw, password);
    pw.Wipe_and_Empty();
    return hr;
}

// The old archive's password, to re-read kept items in a block that must be repacked.
Z7_COM7F_IMF(CUpdateCallback::CryptoGetTextPassword(BSTR *password))
{
    if (!Old || !Old->PasswordDefined) return E_ABORT;
    return StringToBstr(Old->Password, password);
}

} // namespace

extern "C" {

int sz_open(const char *const *volumes, uint32_t volume_count, const sz_callbacks *callbacks, sz_archive **out)
{
    if (!volumes || volume_count == 0 || !out) return SZ_ERR_ARGUMENT;
    *out = NULL;
    sz_archive *arc = new sz_archive;
    for (uint32_t i = 0; i < volume_count; i++) {
        const int fd = ::open(volumes[i], O_RDONLY | O_CLOEXEC);
        if (fd < 0) { delete arc; return SZ_ERR_OPEN; }
        struct stat st;
        if (::fstat(fd, &st) != 0) { ::close(fd); delete arc; return SZ_ERR_OPEN; }
        arc->Volumes.Fds.Add(fd);
        arc->Volumes.Sizes.Add((UInt64)st.st_size);
    }
    CVolumeInStream *inSpec = new CVolumeInStream;
    CMyComPtr<IInStream> inStream(inSpec);
    inSpec->Volumes = &arc->Volumes;

    arc->Handler = new NArchive::N7z::CHandler;
    arc->Archive = arc->Handler;

    COpenCallback *openSpec = new COpenCallback;
    CMyComPtr<IArchiveOpenCallback> openCallback(openSpec);
    openSpec->Arc = arc;
    openSpec->Callbacks = callbacks;

    const UInt64 scanSize = 1 << 23;
    const HRESULT hr = arc->Archive->Open(inStream, &scanSize, openCallback);
    if (hr != S_OK) {
        int r = ResultFromHRESULT(hr);
        if (openSpec->Asked && r != SZ_ERR_STOPPED) r = SZ_ERR_PASSWORD;
        delete arc;
        return r;
    }
    arc->NamesHidden = openSpec->Asked;
    *out = arc;
    return SZ_SUCCESS;
}

void sz_close(sz_archive *archive)
{
    delete archive;
}

int sz_names_hidden(const sz_archive *archive) { return archive && archive->NamesHidden ? 1 : 0; }

int sz_is_solid(const sz_archive *archive)
{
    if (!archive) return 0;
    NCOM::CPropVariant prop;
    if (archive->Archive->GetArchiveProperty(kpidSolid, &prop) == S_OK && prop.vt == VT_BOOL)
        return prop.boolVal != VARIANT_FALSE ? 1 : 0;
    return 0;
}

uint32_t sz_count(const sz_archive *archive)
{
    if (!archive) return 0;
    UInt32 n = 0;
    if (archive->Archive->GetNumberOfItems(&n) != S_OK) return 0;
    return n;
}

int sz_item_info(sz_archive *archive, uint32_t index, sz_item *out)
{
    if (!archive || !out) return SZ_ERR_ARGUMENT;
    memset(out, 0, sizeof(*out));
    IInArchive *a = archive->Archive;
    {
        NCOM::CPropVariant prop;
        RINOK(a->GetProperty(index, kpidPath, &prop))
        archive->PathBuffer.Empty();
        if (prop.vt == VT_BSTR) {
            UString u(prop.bstrVal);
            ConvertUnicodeToUTF8(u, archive->PathBuffer);
        }
        out->path = archive->PathBuffer.Ptr();
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidIsDir, &prop) == S_OK && prop.vt == VT_BOOL)
            out->is_dir = prop.boolVal != VARIANT_FALSE;
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidSize, &prop) == S_OK && prop.vt == VT_UI8) out->size = prop.uhVal.QuadPart;
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidPackSize, &prop) == S_OK && prop.vt == VT_UI8) out->packed = prop.uhVal.QuadPart;
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidMTime, &prop) == S_OK && prop.vt == VT_FILETIME) {
            const UInt64 ft = ((UInt64)prop.filetime.dwHighDateTime << 32) | prop.filetime.dwLowDateTime;
            const Int64 ticks = (Int64)ft - (Int64)116444736000000000ULL;
            Int64 sec = ticks / 10000000;
            Int64 rem = ticks % 10000000;
            if (rem < 0) { rem += 10000000; sec -= 1; }
            out->mtime_sec = sec;
            out->mtime_nsec = (int32_t)(rem * 100);
            out->has_mtime = 1;
        }
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidAttrib, &prop) == S_OK && prop.vt == VT_UI4) {
            const UInt32 attrib = prop.ulVal;
            if (attrib & kAttribUnixExtension) out->posix_mode = attrib >> 16;
        }
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidEncrypted, &prop) == S_OK && prop.vt == VT_BOOL)
            out->encrypted = prop.boolVal != VARIANT_FALSE;
    }
    {
        NCOM::CPropVariant prop;
        if (a->GetProperty(index, kpidIsAnti, &prop) == S_OK && prop.vt == VT_BOOL)
            out->is_anti = prop.boolVal != VARIANT_FALSE;
    }
    return SZ_SUCCESS;
}

int sz_extract(sz_archive *archive, const uint32_t *indices, uint32_t count, int test_only,
               const sz_callbacks *callbacks, const sz_sink *sink)
{
    if (!archive) return SZ_ERR_ARGUMENT;
    CExtractCallback *spec = new CExtractCallback;
    CMyComPtr<IArchiveExtractCallback> cb(spec);
    spec->Arc = archive;
    spec->Callbacks = callbacks;
    spec->Sink = sink;
    std::vector<UInt32> sorted;
    const UInt32 *list = NULL;
    UInt32 n = (UInt32)(Int32)-1;
    if (indices) {
        sorted.assign(indices, indices + count);
        std::sort(sorted.begin(), sorted.end());
        sorted.erase(std::unique(sorted.begin(), sorted.end()), sorted.end());
        if (sorted.empty()) return SZ_SUCCESS;
        list = sorted.data();
        n = (UInt32)sorted.size();
    }
    const HRESULT hr = archive->Archive->Extract(list, n, test_only ? 1 : 0, cb);
    if (hr == S_OK) return SZ_SUCCESS;
    return ResultFromHRESULT(hr);
}

int sz_write(sz_archive *old, const char *out_path, const sz_new_item *items, uint32_t count,
             const sz_options *options, const sz_callbacks *callbacks)
{
    if (!out_path || (!items && count) || !options) return SZ_ERR_ARGUMENT;
    if (options->hide_names && !options->has_password) return SZ_ERR_ARGUMENT;
    for (uint32_t i = 0; i < count; i++)
        if (items[i].kind == SZ_KEEP && (!old || items[i].old_index >= sz_count(old))) return SZ_ERR_ARGUMENT;

    CMyComPtr<IOutArchive> outArchive;
    CMyComPtr<IInArchive> fresh;
    if (old) {
        old->Archive.QueryInterface(IID_IOutArchive, &outArchive);
    } else {
        NArchive::N7z::CHandler *h = new NArchive::N7z::CHandler;
        fresh = h;
        fresh.QueryInterface(IID_IOutArchive, &outArchive);
    }
    if (!outArchive) return SZ_ERR_OTHER;

    {
        // One SetProperties call: the handler resets its options at the start of each call.
        CMyComPtr<ISetProperties> setter;
        outArchive.QueryInterface(IID_ISetProperties, &setter);
        if (!setter) return SZ_ERR_OTHER;
        int level = options->level;
        if (level < 0) level = 0;
        if (level > 9) level = 9;
        const wchar_t *names[6];
        NCOM::CPropVariant values[6];
        UInt32 n = 0;
        names[n] = L"x"; values[n] = (UInt32)level; n++;
        if (level > 0 && options->method == SZ_METHOD_PPMD) { names[n] = L"0"; values[n] = L"PPMd"; n++; }
        names[n] = L"s"; values[n] = options->solid ? true : false; n++;
        if (options->has_password) { names[n] = L"he"; values[n] = options->hide_names ? true : false; n++; }
        if (options->threads > 0) { names[n] = L"mt"; values[n] = (UInt32)options->threads; n++; }
        if (setter->SetProperties(names, values, n) != S_OK) return SZ_ERR_ARGUMENT;
    }

    CVolumes volumes;
    volumes.BasePath = out_path;
    volumes.VolumeSize = options->volume_size;
    volumes.Writable = true;
    {
        // Create the first part now so an existing file is refused before any work.
        const HRESULT hr = volumes.EnsureVolume(0);
        if (hr != S_OK) return SZ_ERR_OPEN;
    }
    CVolumeOutStream *outSpec = new CVolumeOutStream;
    CMyComPtr<IOutStream> outStream(outSpec);
    outSpec->Volumes = &volumes;

    CUpdateCallback *upSpec = new CUpdateCallback;
    CMyComPtr<IArchiveUpdateCallback> up(upSpec);
    upSpec->Old = old;
    upSpec->Items = items;
    upSpec->Count = count;
    upSpec->Options = options;
    upSpec->Callbacks = callbacks;

    const HRESULT hr = outArchive->UpdateItems(outStream, count, up);
    outStream.Release();
    if (hr != S_OK) {
        volumes.RemoveAll();
        int r = ResultFromHRESULT(hr);
        if (upSpec->FailedOpen && r == SZ_ERR_IO) r = SZ_ERR_OPEN;
        return r;
    }
    for (unsigned k = 0; k < volumes.Fds.Size(); k++) {
        if (::fsync(volumes.Fds[k]) != 0) { volumes.RemoveAll(); return SZ_ERR_IO; }
    }
    volumes.CloseAll();
    return SZ_SUCCESS;
}

void sz_forget_keys(void)
{
    // The SDK's global key cache (7zAes.cpp, g_GlobalKeyCache) holds 32 entries, newest first, and drops (wipes) the
    // oldest when a new one comes. 32 distinct placeholders with NumCyclesPower 0x3F (no salt, no hashing: the
    // "key" is the placeholder's bytes) push every real password and key out.
    // Each call's placeholders are new (a call number in them): a placeholder still cached from an earlier call
    // would only move to the front, push nothing out, and let a forgotten key stay (seen in 050 T060).
    static std::atomic<UInt32> calls(0);
    const UInt32 call = calls.fetch_add(1, std::memory_order_relaxed);
    for (unsigned i = 0; i < 32; i++) {
        NCrypto::N7z::CDecoder *decoder = new NCrypto::N7z::CDecoder;
        CMyComPtr<ICompressFilter> filter = decoder;
        ICompressSetDecoderProperties2 *setProps = decoder;
        ICryptoSetPassword *setPassword = decoder;
        const Byte props[1] = { 0x3F };
        if (setProps->SetDecoderProperties2(props, 1) != S_OK) continue;
        const Byte placeholder[7] = { 'f', 'm', (Byte)i,
                                      (Byte)call, (Byte)(call >> 8), (Byte)(call >> 16), (Byte)(call >> 24) };
        setPassword->CryptoSetPassword(placeholder, 7);
        filter->Init();
    }
}

const char *sz_result_name(int result)
{
    switch (result) {
    case SZ_SUCCESS: return "ok";
    case SZ_ERR_OPEN: return "can't open";
    case SZ_ERR_NOT_ARCHIVE: return "not an archive";
    case SZ_ERR_PASSWORD: return "password";
    case SZ_ERR_STOPPED: return "stopped";
    case SZ_ERR_DATA: return "damaged data";
    case SZ_ERR_CRC: return "checksum";
    case SZ_ERR_UNSUPPORTED: return "unsupported method";
    case SZ_ERR_IO: return "read or write error";
    case SZ_ERR_MEMORY: return "out of memory";
    case SZ_ERR_HEADERS: return "damaged headers";
    case SZ_ERR_UNEXPECTED_END: return "unexpected end";
    case SZ_ERR_ARGUMENT: return "bad argument";
    default: return "error";
    }
}

} // extern "C"
