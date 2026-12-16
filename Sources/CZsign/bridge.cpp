#include <chrono>
#include "CZsign.h"
#include "common.h"
#include "archive.h"
#include "bundle.h"
#include "fs.h"
#include "log.h"
#include "openssl.h"
#include "parallel.h"
#include "vfs.h"
#include <condition_variable>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <openssl/sha.h>
#include "third-party/minizip/unzip.h"
#include <algorithm>
#include <list>
#include <set>
#include <cstdlib>
#include <sys/stat.h>
#include <unordered_set>
#ifdef __APPLE__
#include <compression.h>
#endif

namespace {

struct Entry {
    string path;
    unz64_file_pos pos;
    uint64_t size;
    uLong crc;
    int method;
};

/// Where the biggest file's unpacking time went, for the breakdown in the app.
struct Timing {
    double read = 0, inflate = 0, crc = 0, write = 0;
    bool apple = false;
};
Timing g_biggest;
double g_phases[2]; // creating folders, writing files

using Clock = chrono::steady_clock;
double seconds(Clock::time_point start) { return chrono::duration<double>(Clock::now() - start).count(); }

bool safePath(const string &path) {
    if (path.empty() || path[0] == '/' || path.find(':') != string::npos || path.find('\\') != string::npos) {
        return false;
    }
    size_t start = 0;
    while (start <= path.size()) {
        size_t end = path.find('/', start);
        if (end == string::npos) end = path.size();
        if (path.compare(start, end - start, "..") == 0) return false;
        start = end + 1;
    }
    return true;
}

bool finish(FILE *out, bool ok) {
    if (ok) {
        fflush(out);
        Zip::MarkUnpacked(fileno(out));
    }
    fclose(out);
    return ok;
}

bool isMachO(const uint8_t *data) {
    uint32_t magic;
    memcpy(&magic, data, sizeof(magic));
    return magic == 0xfeedface || magic == 0xcefaedfe || magic == 0xfeedfacf || magic == 0xcffaedfe ||
           magic == 0xcafebabe || magic == 0xbebafeca;
}

/// Files zsign reads or rewrites, so they must exist on disk: plists, the strings it may edit,
/// the profile and old signatures. Mach-O files are recognised from their first bytes.
bool mustWrite(const string &path) {
    size_t slash = path.rfind('/');
    string name = slash == string::npos ? path : path.substr(slash + 1);
    auto endsWith = [&](const char *suffix) {
        size_t n = strlen(suffix);
        return name.size() >= n && name.compare(name.size() - n, n, suffix) == 0;
    };
    return endsWith(".plist") || name == "InfoPlist.strings" || name == "embedded.mobileprovision" ||
           path.find("_CodeSignature/") != string::npos;
}

/// Writes a big file on its own thread, so writing overlaps inflating. Holds a few
/// buffers at most; put() waits when the disk falls behind.
class AsyncWriter {
public:
    explicit AsyncWriter(FILE *out) : out(out), thread([this] { run(); }) {}
    ~AsyncWriter() { finish(); }

    bool put(const uint8_t *data, size_t n) {
        std::unique_lock<std::mutex> lock(mutex);
        changed.wait(lock, [&] { return queue.size() < 4 || failed; });
        if (failed) return false;
        vector<uint8_t> chunk;
        if (!spare.empty()) {
            chunk = std::move(spare.back());
            spare.pop_back();
        }
        chunk.assign(data, data + n);
        queue.push_back(std::move(chunk));
        changed.notify_all();
        return true;
    }

    /// Waits for everything queued to be written. Returns false if any write failed.
    bool finish() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            done = true;
            changed.notify_all();
        }
        if (thread.joinable()) thread.join();
        return !failed;
    }

private:
    void run() {
        std::unique_lock<std::mutex> lock(mutex);
        while (true) {
            changed.wait(lock, [&] { return !queue.empty() || done; });
            if (queue.empty()) return;
            vector<uint8_t> chunk = std::move(queue.front());
            queue.pop_front();
            lock.unlock();
            bool ok = fwrite(chunk.data(), 1, chunk.size(), out) == chunk.size();
            lock.lock();
            if (!ok) failed = true;
            spare.push_back(std::move(chunk));
            changed.notify_all();
        }
    }

    FILE *out;
    std::mutex mutex;
    std::condition_variable changed;
    std::deque<vector<uint8_t>> queue;
    vector<vector<uint8_t>> spare;
    bool done = false, failed = false;
    std::thread thread;
};

/// Where an unpacked file goes: to disk, or (resources zsign only hashes) into SHA-1 and
/// SHA-256 and the virtual file table, decided from the first four bytes.
class Sink {
public:
    Sink(const string &file, uint64_t size, bool write, Timing *t) : file(file), size(size), write(write), t(t) {}

    bool put(const uint8_t *data, size_t n) {
        if (!decided) {
            if (head.size() + n < 4 && head.size() + n < size) {
                head.append((const char *)data, n);
                return true;
            }
            if (!head.empty()) {
                string all = head + string((const char *)data, n);
                head.clear();
                return decide((const uint8_t *)all.data(), all.size()) && emit((const uint8_t *)all.data(), all.size());
            }
            if (!decide(data, n)) return false;
        }
        return emit(data, n);
    }

    bool close(bool ok) {
        if (!decided) {
            string rest = head;
            head.clear();
            if (!decide((const uint8_t *)rest.data(), rest.size()) || !emit((const uint8_t *)rest.data(), rest.size())) ok = false;
        }
        if (writer && !writer->finish()) ok = false;
        writer.reset();
        if (out) return finish(out, ok);
        if (!ok || !hashing) return false;
        uint8_t sha1[SHA_DIGEST_LENGTH], sha256[SHA256_DIGEST_LENGTH];
        SHA1_Final(sha1, &ctx1);
        SHA256_Final(sha256, &ctx256);
        ZVirtual::Add(file, string((const char *)sha1, sizeof(sha1)), string((const char *)sha256, sizeof(sha256)));
        return true;
    }

private:
    bool decide(const uint8_t *data, size_t n) {
        decided = true;
        if (write || (n >= 4 && isMachO(data))) {
            out = fopen(file.c_str(), "wb");
            if (out && size >= (16 << 20)) writer.reset(new AsyncWriter(out));
            return out != nullptr;
        }
        hashing = true;
        SHA1_Init(&ctx1);
        SHA256_Init(&ctx256);
        return true;
    }

    bool emit(const uint8_t *data, size_t n) {
        if (n == 0) return true;
        auto start = Clock::now();
        bool ok = true;
        if (writer) {
            ok = writer->put(data, n); // measures only waiting for the writer
        } else if (out) {
            ok = fwrite(data, 1, n, out) == n;
        } else {
            SHA1_Update(&ctx1, data, n);
            SHA256_Update(&ctx256, data, n);
        }
        if (t) t->write += seconds(start);
        return ok;
    }

    const string &file;
    uint64_t size;
    bool write;
    Timing *t;
    bool decided = false, hashing = false;
    string head;
    FILE *out = nullptr;
    std::unique_ptr<AsyncWriter> writer;
    SHA_CTX ctx1;
    SHA256_CTX ctx256;
};

#ifdef __APPLE__
/// Inflates with libcompression, which is quicker than zlib on Apple chips, reading the
/// compressed bytes raw and checking the CRC itself.
bool inflateApple(unzFile zip, const Entry &entry, Sink &sink, vector<char> &buffer, Timing *t) {
    int method = 0, level = 0;
    if (UNZ_OK != unzOpenCurrentFile2(zip, &method, &level, 1)) return false;
    compression_stream stream;
    if (COMPRESSION_STATUS_OK != compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)) {
        unzCloseCurrentFile(zip);
        return false;
    }
    vector<uint8_t> input(1 << 20);
    uint8_t *output = (uint8_t *)buffer.data();
    stream.src_size = 0;
    stream.dst_ptr = output;
    stream.dst_size = buffer.size();
    uLong crc = crc32(0, nullptr, 0);
    uint64_t total = 0;
    bool eof = false, ok = true;
    while (ok) {
        Clock::time_point start;
        if (stream.src_size == 0 && !eof) {
            start = Clock::now();
            int got = unzReadCurrentFile(zip, input.data(), (unsigned)input.size());
            if (t) t->read += seconds(start);
            if (got < 0) { ok = false; break; }
            eof = got == 0;
            stream.src_ptr = input.data();
            stream.src_size = (size_t)got;
        }
        start = Clock::now();
        compression_status status = compression_stream_process(&stream, eof ? COMPRESSION_STREAM_FINALIZE : 0);
        if (t) t->inflate += seconds(start);
        if (status == COMPRESSION_STATUS_ERROR) { ok = false; break; }
        size_t produced = buffer.size() - stream.dst_size;
        if (produced > 0) {
            start = Clock::now();
            crc = crc32(crc, output, (uInt)produced);
            if (t) t->crc += seconds(start);
            ok = sink.put(output, produced);
            total += produced;
            stream.dst_ptr = output;
            stream.dst_size = buffer.size();
        }
        if (status == COMPRESSION_STATUS_END) break;
        if (eof && stream.src_size == 0 && produced == 0) ok = false; // the data stopped short
    }
    compression_stream_destroy(&stream);
    unzCloseCurrentFile(zip);
    return ok && total == entry.size && crc == entry.crc;
}
#endif

bool extractOne(unzFile zip, const Entry &entry, const string &root, vector<char> &buffer, Timing *t) {
    if (UNZ_OK != unzGoToFilePos64(zip, &entry.pos)) return false;
    string file = root + "/" + entry.path;
    bool write = mustWrite(entry.path);
#ifdef __APPLE__
    if (entry.method == Z_DEFLATED && entry.size >= (1 << 20)) {
        Timing attempt;
        Sink sink(file, entry.size, write, t ? &attempt : nullptr);
        if (sink.close(inflateApple(zip, entry, sink, buffer, t ? &attempt : nullptr))) {
            if (t) { *t = attempt; t->apple = true; }
            return true;
        }
        ZVirtual::Remove(file);
        if (UNZ_OK != unzGoToFilePos64(zip, &entry.pos)) return false; // fall back to zlib
    }
#endif
    if (UNZ_OK != unzOpenCurrentFile(zip)) return false;
    Sink sink(file, entry.size, write, t);
    bool ok = true;
    int read = 0;
    while (ok) {
        auto start = Clock::now();
        read = unzReadCurrentFile(zip, buffer.data(), (unsigned)buffer.size());
        if (t) t->inflate += seconds(start); // read, inflate and CRC together here
        if (read <= 0) break;
        ok = sink.put((const uint8_t *)buffer.data(), (size_t)read);
    }
    if (read < 0) ok = false;
    if (UNZ_OK != unzCloseCurrentFile(zip)) ok = false; // checks the CRC
    return sink.close(ok);
}

} // namespace

/// Extracts on every core: each thread opens the zip itself and inflates its share of the files.
extern "C" int czsign_extract(const char *ipa, const char *folder) {
    g_biggest = Timing();
    ZVirtual::Clear();
    g_phases[0] = g_phases[1] = 0;
    unzFile zip = unzOpen64(ipa);
    if (!zip) return -1;
    vector<Entry> files;
    vector<string> folders;
    int status = unzGoToFirstFile(zip);
    while (status == UNZ_OK) {
        unz_file_info64 info;
        char name[PATH_MAX] = {0};
        if (UNZ_OK != unzGetCurrentFileInfo64(zip, &info, name, sizeof(name) - 1, nullptr, 0, nullptr, 0)) break;
        string path = name;
        if (safePath(path)) {
            if (path.back() == '/') {
                folders.push_back(path);
            } else {
                Entry entry{path, {}, info.uncompressed_size, info.crc, (int)info.compression_method};
                unzGetFilePos64(zip, &entry.pos);
                files.push_back(entry);
                size_t slash = path.rfind('/');
                if (slash != string::npos) folders.push_back(path.substr(0, slash + 1));
            }
        }
        status = unzGoToNextFile(zip);
    }
    unzClose(zip);
    if (status != UNZ_END_OF_LIST_OF_FILE) return -2;

    // Create every folder up front, so the threads only ever write files: each one once,
    // with one mkdir, a level at a time (parents first) and each level on every core.
    // (zsign's CreateFolder would mkdir every parent up from / for each of them.)
    auto phase = Clock::now();
    vector<vector<string>> levels;
    {
        std::unordered_set<string> all;
        for (const string &f : folders) {
            for (size_t slash = f.find('/'); slash != string::npos; slash = f.find('/', slash + 1)) {
                all.insert(f.substr(0, slash));
            }
        }
        for (const string &f : all) {
            size_t depth = (size_t)std::count(f.begin(), f.end(), '/');
            if (levels.size() <= depth) levels.resize(depth + 1);
            levels[depth].push_back(f);
        }
    }
    for (const vector<string> &level : levels) {
        bool made = ParallelFor(level.size(), [&](size_t i) {
            string path = string(folder) + "/" + level[i];
            return 0 == mkdir(path.c_str(), 0755) || EEXIST == errno;
        });
        if (!made) return -3;
    }
    g_phases[0] = seconds(phase);
    phase = Clock::now();

    // Largest files first, so the threads finish at about the same time. Each thread
    // keeps its own handle on the zip, made the first time it takes a file.
    std::sort(files.begin(), files.end(), [](const Entry &a, const Entry &b) { return a.size > b.size; });
    string root = folder;
    size_t cores = std::max(1u, std::thread::hardware_concurrency());
    size_t threads = std::min(files.size(), cores);
    std::atomic<size_t> next(0);
    std::atomic<bool> failed(false);
    bool ok = ParallelFor(threads, [&](size_t) {
        unzFile own = unzOpen64(ipa);
        if (!own) return false;
        vector<char> buffer(1 << 20);
        bool good = true;
        for (size_t i; good && !failed && (i = next++) < files.size();) {
            good = extractOne(own, files[i], root, buffer, i == 0 ? &g_biggest : nullptr);
        }
        unzClose(own);
        if (!good) failed = true;
        return good;
    });
    g_phases[1] = seconds(phase);
    return ok ? 0 : -4;
}

/// Reads Payload/<App>.app/<name> without unpacking anything else.
extern "C" long czsign_read_app_file(const char *ipa, const char *name, void **out) {
    *out = nullptr;
    unzFile zip = unzOpen64(ipa);
    if (!zip) return -1;
    long result = -2;
    for (int s = unzGoToFirstFile(zip); s == UNZ_OK; s = unzGoToNextFile(zip)) {
        unz_file_info64 info;
        char path[PATH_MAX] = {0};
        if (UNZ_OK != unzGetCurrentFileInfo64(zip, &info, path, sizeof(path) - 1, nullptr, 0, nullptr, 0)) break;
        // Payload/X.app/<name>, with X.app directly under Payload.
        string p = path;
        size_t app = p.find(".app/");
        if (p.rfind("Payload/", 0) != 0 || app == string::npos || p.find('/', 8) != app + 4) continue;
        if (p.compare(app + 5, string::npos, name) != 0) continue;
        if (info.uncompressed_size > (1ull << 31)) break;
        char *data = (char *)malloc(info.uncompressed_size + 1);
        if (data && UNZ_OK == unzOpenCurrentFile(zip)) {
            int read = unzReadCurrentFile(zip, data, (unsigned)info.uncompressed_size);
            unzCloseCurrentFile(zip);
            if (read >= 0 && (uint64_t)read == info.uncompressed_size) {
                *out = data;
                data = nullptr;
                result = read;
            }
        }
        free(data);
        break;
    }
    unzClose(zip);
    return result;
}

static double since(chrono::steady_clock::time_point start) {
    return chrono::duration<double>(chrono::steady_clock::now() - start).count();
}

extern "C" int czsign_sign(const char *ipa, const char *folder, const char *p12, const char *password,
                           const char *const *profiles, int profile_count, int keep_extensions,
                           const char *bundle_id, const char *output, void **plan,
                           double *sign_seconds, double *pack_seconds) {
    if (plan) *plan = nullptr;
    auto start = chrono::steady_clock::now();
    ZLog::SetLogLever(ZLog::E_NONE);
    // One profile per bundle (the app first, then any extensions kept); zsign gives each
    // bundle the profile whose application identifier ends with its bundle ID.
    list<ZSignAsset> assets;
    for (int i = 0; i < profile_count; i++) {
        assets.emplace_back();
        if (!assets.back().Init("", p12, profiles[i], "", password, false, true, false)) return -1;
    }
    if (assets.empty()) return -1;

    ZBundle bundle;
    bundle.m_bRemoveExtensions = !keep_extensions;
    vector<string> none;
    if (!bundle.SignFolder(&assets, folder, bundle_id, "", "", none, none, true, false, false, false)) return -2;

    size_t pos = bundle.m_strAppFolder.rfind("Payload");
    if (pos == string::npos || pos == 0) return -3;
    string base = bundle.m_strAppFolder.substr(0, pos - 1);
    if (sign_seconds) *sign_seconds = since(start);
    start = chrono::steady_clock::now();
    if (plan) {
        int status = 0;
        ZipPlan *made = Zip::Plan(base, ipa, status);
        if (made) {
            *plan = made;
            if (pack_seconds) *pack_seconds = since(start);
            return 0;
        }
        if (status == 0) return -4; // otherwise it needs the file packer
    }
    bool packed = Zip::ArchiveReusing(base, output, ipa);
    if (pack_seconds) *pack_seconds = since(start);
    return packed ? 0 : -4;
}

extern "C" uint64_t czsign_plan_size(const void *plan) {
    return Zip::PlanSize((const ZipPlan *)plan);
}

extern "C" int64_t czsign_plan_read(const void *plan, uint64_t offset, void *buffer, size_t length) {
    return Zip::PlanRead((const ZipPlan *)plan, offset, buffer, length);
}

extern "C" void czsign_plan_free(void *plan) {
    Zip::PlanFree((ZipPlan *)plan);
}

extern "C" int czsign_biggest_file_timing(double *read, double *inflate, double *crc, double *write) {
    *read = g_biggest.read;
    *inflate = g_biggest.inflate;
    *crc = g_biggest.crc;
    *write = g_biggest.write;
    return g_biggest.apple ? 1 : 0;
}

extern "C" void czsign_unpack_phases(double *folders, double *files) {
    *folders = g_phases[0];
    *files = g_phases[1];
}

/// The app extensions in an IPA, as "PlugIns/Name.appex" lines (malloc'd; free it). Returns
/// how many, or -1 if the IPA can't be read.
extern "C" int czsign_list_extensions(const char *ipa, char **out) {
    *out = nullptr;
    unzFile zip = unzOpen64(ipa);
    if (!zip) return -1;
    std::set<string> found;
    for (int s = unzGoToFirstFile(zip); s == UNZ_OK; s = unzGoToNextFile(zip)) {
        char name[PATH_MAX] = {0};
        if (UNZ_OK != unzGetCurrentFileInfo64(zip, nullptr, name, sizeof(name) - 1, nullptr, 0, nullptr, 0)) break;
        // Payload/X.app/(PlugIns|Extensions)/Y.appex/...
        string p = name;
        size_t app = p.find(".app/");
        if (p.rfind("Payload/", 0) != 0 || app == string::npos || p.find('/', 8) != app + 4) continue;
        string rest = p.substr(app + 5);
        for (const char *dir : {"PlugIns/", "Extensions/"}) {
            if (rest.rfind(dir, 0) != 0) continue;
            size_t end = rest.find(".appex/", strlen(dir));
            if (end != string::npos && rest.find('/', strlen(dir)) == end + 6) found.insert(rest.substr(0, end + 6));
        }
    }
    unzClose(zip);
    string joined;
    for (const string &f : found) joined += f + "\n";
    *out = strdup(joined.c_str());
    return (int)found.size();
}
