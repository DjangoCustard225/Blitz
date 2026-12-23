// Unpacks an IPA on every core, straight into what signing needs: files zsign reads or rewrites
// go to disk, everything else is only hashed (see vfs.h).
#define OPENSSL_SUPPRESS_DEPRECATED // the SHA1_ and SHA256_ calls still work and are simpler than EVP
#include "CZsign.h"
#include "archive.h"
#include "parallel.h"
#include "vfs.h"
#include "zipindex.h"
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <openssl/sha.h>
#include <set>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_set>
#include <zlib.h>
#ifdef __APPLE__
#include <compression.h>
#endif

namespace {

constexpr size_t kChunk = 1 << 20;
/// Files at least this big are checked, hashed and written on threads of their own.
constexpr uint64_t kPipelined = 8 << 20;
/// Files at least this big are inflated by libcompression, where there is one.
constexpr uint64_t kApple = 1 << 20;

using Clock = std::chrono::steady_clock;
double seconds(Clock::time_point start) { return std::chrono::duration<double>(Clock::now() - start).count(); }

/// Where the biggest file's unpacking time went, for the breakdown in the app.
struct Timing {
    double read = 0, inflate = 0, wait = 0;
    bool apple = false;
};
Timing g_biggest;
double g_phases[2]; // creating folders, writing files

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

/// What is done with a file's bytes: always a CRC, then either writing them or both hashes.
/// `lane` splits the work in two for the pipeline; the lanes share no state.
class Consumer {
public:
    ~Consumer() {
        if (out >= 0) close(out);
    }

    bool open(const string &file, bool write) {
        if (write) {
            out = ::open(file.c_str(), O_CREAT | O_WRONLY | O_TRUNC, 0644);
            return out >= 0;
        }
        SHA1_Init(&sha1);
        SHA256_Init(&sha256);
        return true;
    }

    int lanes() const { return 2; }

    bool consume(int lane, const uint8_t *data, size_t n) {
        if (lane == 0) {
            crc = crc32(crc, data, (uInt)n);
            if (out < 0) SHA1_Update(&sha1, data, n);
            return true;
        }
        if (out < 0) {
            SHA256_Update(&sha256, data, n);
            return true;
        }
        while (n > 0) {
            ssize_t wrote = write(out, data, n);
            if (wrote < 0 && errno == EINTR) continue;
            if (wrote <= 0) return false;
            data += wrote;
            n -= (size_t)wrote;
        }
        return true;
    }

    /// Checks the CRC, then marks the file as unpacked or records its hashes.
    bool finish(const string &file, uint32_t expected) {
        if ((uint32_t)crc != expected) return false;
        if (out >= 0) {
            Zip::MarkUnpacked(out);
            int fd = out;
            out = -1;
            return 0 == close(fd);
        }
        uint8_t digest1[SHA_DIGEST_LENGTH], digest256[SHA256_DIGEST_LENGTH];
        SHA1_Final(digest1, &sha1);
        SHA256_Final(digest256, &sha256);
        ZVirtual::Add(file, string((const char *)digest1, sizeof(digest1)), string((const char *)digest256, sizeof(digest256)));
        return true;
    }

private:
    int out = -1;
    uLong crc = 0;
    SHA_CTX sha1;
    SHA256_CTX sha256;
};

/// Runs a consumer's lanes on a thread each, so for a big file they overlap the inflating
/// (which can't be split) instead of adding to it. A few buffers go round; nothing is copied.
class Pipeline {
public:
    explicit Pipeline(Consumer &consumer) : consumer(consumer) {
        for (auto &b : buffers) b.resize(kChunk);
        used.assign((size_t)consumer.lanes(), 0);
        for (int lane = 0; lane < consumer.lanes(); lane++) {
            threads.emplace_back([this, lane] { run(lane); });
        }
    }
    ~Pipeline() { finish(); }

    /// A free buffer to fill; waits for the slowest lane. Null once a lane has failed.
    uint8_t *acquire() {
        std::unique_lock<std::mutex> lock(mutex);
        changed.wait(lock, [&] { return failed || made - *std::min_element(used.begin(), used.end()) < kBuffers; });
        return failed ? nullptr : buffers[made % kBuffers].data();
    }

    void commit(size_t n) {
        std::lock_guard<std::mutex> lock(mutex);
        lengths[made++ % kBuffers] = n;
        changed.notify_all();
    }

    bool finish() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            done = true;
            changed.notify_all();
        }
        for (auto &t : threads) t.join();
        threads.clear();
        return !failed;
    }

private:
    static constexpr size_t kBuffers = 4;

    void run(int lane) {
#ifdef __APPLE__
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
#endif
        std::unique_lock<std::mutex> lock(mutex);
        while (true) {
            changed.wait(lock, [&] { return used[lane] < made || done; });
            if (used[lane] == made || failed) return;
            size_t slot = used[lane] % kBuffers, n = lengths[slot];
            lock.unlock();
            bool ok = consumer.consume(lane, buffers[slot].data(), n);
            lock.lock();
            used[lane]++;
            if (!ok) failed = true;
            changed.notify_all();
        }
    }

    Consumer &consumer;
    std::mutex mutex;
    std::condition_variable changed;
    vector<uint8_t> buffers[kBuffers];
    size_t lengths[kBuffers] = {};
    size_t made = 0;
    vector<size_t> used; // buffers each lane is through with
    bool done = false, failed = false;
    vector<std::thread> threads;
};

/// Where an unpacked file goes, decided from its first bytes.
class FileOutput {
public:
    FileOutput(const string &file, const ZipEntry &entry, vector<uint8_t> &own, Timing *t)
        : file(file), entry(entry), own(own), t(t) {}

    uint8_t *acquire(size_t &room) {
        room = kChunk;
        if (!pipeline) return own.data();
        auto start = Clock::now();
        uint8_t *buffer = pipeline->acquire();
        if (t) t->wait += seconds(start);
        return buffer;
    }

    /// Takes the `n` bytes put in the last buffer acquired. All but the last are full ones.
    bool commit(const uint8_t *data, size_t n) {
        if (!decided) {
            decided = true;
            if (!consumer.open(file, mustWrite(entry.name) || (n >= 4 && isMachO(data)))) return false;
            if (entry.usize >= kPipelined) {
                pipeline.reset(new Pipeline(consumer));
                uint8_t *first = pipeline->acquire();
                if (!first) return false;
                memcpy(first, data, n);
            }
        }
        if (pipeline) {
            pipeline->commit(n);
            return true;
        }
        auto start = Clock::now();
        bool ok = true;
        for (int lane = 0; lane < consumer.lanes(); lane++) ok = consumer.consume(lane, data, n) && ok;
        if (t) t->wait += seconds(start);
        return ok;
    }

    bool finish(bool ok) {
        if (ok && !decided) ok = commit(own.data(), 0); // an empty file
        if (pipeline) {
            auto start = Clock::now();
            ok = pipeline->finish() && ok;
            if (t) t->wait += seconds(start);
        }
        return ok && consumer.finish(file, entry.crc);
    }

private:
    const string &file;
    const ZipEntry &entry;
    vector<uint8_t> &own;
    Timing *t;
    bool decided = false;
    Consumer consumer; // must outlive the pipeline
    std::unique_ptr<Pipeline> pipeline;
};

/// Collects an entry in memory.
class MemoryOutput {
public:
    MemoryOutput(uint8_t *data, size_t size) : data(data), size(size) {}

    uint8_t *acquire(size_t &room) {
        room = size - done;
        return room > 0 ? data + done : &spare; // room for one byte too many, to notice it
    }
    bool commit(const uint8_t *, size_t n) {
        done += n;
        return true;
    }

private:
    uint8_t *data;
    size_t size, done = 0;
    uint8_t spare = 0;
};

/// One thread's hold on the zip: its descriptor, buffers and inflate state, reused for every file.
class Reader {
public:
    Reader(const string &ipa, const ZipIndex &index) : index(index), input(kChunk) {
        fd = open(ipa.c_str(), O_RDONLY);
    }
    ~Reader() {
        if (fd >= 0) close(fd);
        if (inflating) inflateEnd(&zlib);
    }
    bool ok() const { return fd >= 0; }

    /// Feeds an entry's contents to `out`, and checks that all of it came.
    template <typename Output>
    bool read(const ZipEntry &entry, Output &out, bool apple, Timing *t) {
        if ((entry.flags & 1) || !start(entry, t)) return false; // encrypted, or damaged
        if (entry.method == 0) return stored(entry, out, t);
        if (entry.method != Z_DEFLATED) return false;
#ifdef __APPLE__
        if (apple) return inflateApple(entry, out, t);
#endif
        return inflateZlib(entry, out, t);
    }

private:
    /// Reads the local header and as much of the data as fits, usually all of it.
    bool start(const ZipEntry &entry, Timing *t) {
        auto began = Clock::now();
        size_t most = (size_t)std::min<uint64_t>(input.size(), 30 + entry.name.size() + 64 + entry.csize);
        size_t got = 0;
        while (got < most) { // may meet the end of the file: the 64 is a guess at the extra field
            ssize_t n = pread(fd, input.data() + got, most - got, (off_t)(entry.header + got));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            got += (size_t)n;
        }
        if (t) t->read += seconds(began);
        size_t skip = got >= 30 ? LocalHeaderSize(input.data()) : 0;
        if (skip == 0) return false;
        at = entry.header + skip;
        left = entry.csize;
        index.setDataOffset(entry, at);
        next = input.data() + std::min(skip, got);
        ready = (size_t)std::min<uint64_t>(got - std::min(skip, got), left);
        at += ready;
        left -= ready;
        return true;
    }

    bool refill(Timing *t) {
        auto began = Clock::now();
        ready = (size_t)std::min<uint64_t>(input.size(), left);
        next = input.data();
        bool ok = PreadAll(fd, input.data(), ready, at);
        at += ready;
        left -= ready;
        if (t) t->read += seconds(began);
        return ok;
    }

    template <typename Output>
    bool stored(const ZipEntry &entry, Output &out, Timing *t) {
        if (entry.csize != entry.usize) return false;
        for (uint64_t total = 0; total < entry.usize;) {
            size_t room = 0;
            uint8_t *buffer = out.acquire(room);
            if (!buffer) return false;
            size_t n = (size_t)std::min<uint64_t>(room, entry.usize - total), have = std::min(n, ready);
            auto began = Clock::now();
            memcpy(buffer, next, have);
            next += have;
            ready -= have;
            if (n > have) {
                if (!PreadAll(fd, buffer + have, n - have, at)) return false;
                at += n - have;
                left -= n - have;
            }
            if (t) t->read += seconds(began);
            if (!out.commit(buffer, n)) return false;
            total += n;
        }
        return true;
    }

    template <typename Output>
    bool inflateZlib(const ZipEntry &entry, Output &out, Timing *t) {
        if (!inflating) {
            if (Z_OK != inflateInit2(&zlib, -MAX_WBITS)) return false;
            inflating = true;
        } else if (Z_OK != inflateReset(&zlib)) {
            return false;
        }
        uint64_t total = 0;
        for (int status = Z_OK; status != Z_STREAM_END;) {
            size_t room = 0;
            uint8_t *buffer = out.acquire(room);
            if (!buffer) return false;
            zlib.next_out = buffer;
            zlib.avail_out = (uInt)std::max<size_t>(room, 1);
            while (zlib.avail_out > 0 && status != Z_STREAM_END) {
                if (ready == 0 && left > 0 && !refill(t)) return false;
                zlib.next_in = (Bytef *)next;
                zlib.avail_in = (uInt)ready;
                auto began = Clock::now();
                status = inflate(&zlib, Z_NO_FLUSH);
                if (t) t->inflate += seconds(began);
                next = zlib.next_in;
                ready = zlib.avail_in;
                if (status != Z_OK && status != Z_STREAM_END) return false; // damaged, or stops short
            }
            size_t n = (size_t)(zlib.next_out - buffer);
            total += n;
            if (total > entry.usize || (n > 0 && !out.commit(buffer, n))) return false;
        }
        return total == entry.usize;
    }

#ifdef __APPLE__
    /// libcompression is quicker than zlib on Apple chips.
    template <typename Output>
    bool inflateApple(const ZipEntry &entry, Output &out, Timing *t) {
        compression_stream stream;
        if (COMPRESSION_STATUS_OK != compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)) {
            return false;
        }
        uint64_t total = 0;
        bool ok = true;
        for (compression_status status = COMPRESSION_STATUS_OK; ok && status != COMPRESSION_STATUS_END;) {
            size_t room = 0;
            uint8_t *buffer = out.acquire(room);
            if (!buffer) { ok = false; break; }
            stream.dst_ptr = buffer;
            stream.dst_size = std::max<size_t>(room, 1);
            while (stream.dst_size > 0 && status != COMPRESSION_STATUS_END) {
                if (ready == 0 && left > 0 && !refill(t)) { ok = false; break; }
                stream.src_ptr = next;
                stream.src_size = ready;
                size_t before = stream.dst_size;
                bool last = left == 0;
                auto began = Clock::now();
                status = compression_stream_process(&stream, last ? COMPRESSION_STREAM_FINALIZE : 0);
                if (t) t->inflate += seconds(began);
                bool stuck = stream.src_size == ready && stream.dst_size == before;
                next = stream.src_ptr;
                ready = stream.src_size;
                if (status == COMPRESSION_STATUS_ERROR || (stuck && status != COMPRESSION_STATUS_END)) {
                    ok = false; // damaged, or stops short
                    break;
                }
            }
            size_t n = (size_t)(stream.dst_ptr - buffer);
            total += n;
            if (ok) ok = total <= entry.usize && (n == 0 || out.commit(buffer, n));
        }
        compression_stream_destroy(&stream);
        return ok && total == entry.usize;
    }
#endif

    const ZipIndex &index;
    int fd = -1;
    vector<uint8_t> input;
    const uint8_t *next = nullptr; // compressed bytes read but not used yet, and how many
    size_t ready = 0;
    uint64_t at = 0, left = 0; // where the rest is in the zip, and how much
    z_stream zlib = {};
    bool inflating = false;
};

bool extractOne(Reader &reader, const ZipEntry &entry, const string &root, vector<uint8_t> &buffer, Timing *t) {
    string file = root + "/" + entry.name;
#ifdef __APPLE__
    if (entry.method == Z_DEFLATED && entry.usize >= kApple) {
        Timing attempt;
        attempt.apple = true;
        FileOutput out(file, entry, buffer, t ? &attempt : nullptr);
        if (out.finish(reader.read(entry, out, true, t ? &attempt : nullptr))) {
            if (t) *t = attempt;
            return true;
        } // otherwise fall back to zlib
    }
#endif
    FileOutput out(file, entry, buffer, t);
    return out.finish(reader.read(entry, out, false, t));
}

/// Whether a file belongs to the app's extensions, which zsign removes unless they are kept.
bool isExtension(const ZipIndex &index, const string &name) {
    for (const char *folder : {"PlugIns/", "Extensions/"}) {
        if (name.compare(0, index.app.size(), index.app) == 0 &&
            name.compare(index.app.size(), strlen(folder), folder) == 0) return true;
    }
    return false;
}

} // namespace

/// Each thread reads the zip for itself and unpacks its share of the files.
extern "C" int czsign_extract(const char *ipa, const char *folder, int part) {
    if (part != CZSIGN_ONLY_EXTENSIONS) {
        g_biggest = Timing();
        g_phases[0] = g_phases[1] = 0;
        ZVirtual::Clear();
    }
    auto index = ZipIndex::Open(ipa);
    if (!index) return -1;
    // With several apps inside there is no telling which one zsign will take.
    bool split = part != CZSIGN_EVERYTHING && index->apps == 1;
    if (!split && part == CZSIGN_ONLY_EXTENSIONS) return 0; // they came with the rest

    // Create every folder up front, so the threads only ever write files: each one once,
    // with one mkdir, a level at a time (parents first) and each level on every core.
    // (zsign's CreateFolder would mkdir every parent up from / for each of them.)
    auto phase = Clock::now();
    vector<const ZipEntry *> files;
    vector<vector<string>> levels;
    std::unordered_set<string> seen;
    string last;
    for (const ZipEntry &entry : index->entries) {
        const string &path = entry.name;
        if (!safePath(path) || index->find(path) != &entry) continue; // of duplicates, the last counts
        if (split && isExtension(*index, path) != (part == CZSIGN_ONLY_EXTENSIONS)) continue;
        if (path.back() != '/') files.push_back(&entry);
        string parent = path.substr(0, path.rfind('/') + 1);
        if (parent == last) continue;
        last = parent;
        for (size_t slash = parent.size(); slash-- > 0;) {
            if (parent[slash] != '/') continue;
            string above = parent.substr(0, slash);
            if (!seen.insert(above).second) break; // so its parents are there too
            size_t depth = (size_t)std::count(above.begin(), above.end(), '/');
            if (levels.size() <= depth) levels.resize(depth + 1);
            levels[depth].push_back(above);
        }
    }
    for (const vector<string> &level : levels) {
        bool made = ParallelFor(level.size(), [&](size_t i) {
            string path = string(folder) + "/" + level[i];
            return 0 == mkdir(path.c_str(), 0755) || EEXIST == errno;
        });
        if (!made) return -3;
    }
    g_phases[0] += seconds(phase);
    phase = Clock::now();

    // Largest files first, so the threads finish at about the same time.
    std::sort(files.begin(), files.end(), [](const ZipEntry *a, const ZipEntry *b) { return a->usize > b->usize; });
    string root = folder;
    size_t cores = std::max(1u, std::thread::hardware_concurrency());
    std::atomic<size_t> next(0);
    std::atomic<bool> failed(false);
    bool ok = ParallelFor(std::min(files.size(), cores), [&](size_t) {
        Reader reader(ipa, *index);
        vector<uint8_t> buffer(kChunk);
        bool good = reader.ok();
        for (size_t i; good && !failed && (i = next++) < files.size();) {
            bool timed = i == 0 && part != CZSIGN_ONLY_EXTENSIONS;
            good = extractOne(reader, *files[i], root, buffer, timed ? &g_biggest : nullptr);
        }
        if (!good) failed = true;
        return good;
    });
    g_phases[1] += seconds(phase);
    return ok ? 0 : -4;
}

/// Reads Payload/<App>.app/<name> without unpacking anything else.
extern "C" long czsign_read_app_file(const char *ipa, const char *name, void **out) {
    *out = nullptr;
    auto index = ZipIndex::Open(ipa);
    if (!index || index->apps == 0) return -1;
    const ZipEntry *entry = index->find(index->app + name);
    if (!entry || entry->usize > (1ull << 31)) return -2;
    Reader reader(ipa, *index);
    uint8_t *data = (uint8_t *)malloc((size_t)entry->usize + 1);
    MemoryOutput memory(data, (size_t)entry->usize);
    if (!data || !reader.ok() || !reader.read(*entry, memory, false, nullptr) ||
        crc32(0, data, (uInt)entry->usize) != entry->crc) {
        free(data);
        return -2;
    }
    *out = data;
    return (long)entry->usize;
}

/// The app extensions in an IPA, as "PlugIns/Name.appex" lines (malloc'd; free it). Returns
/// how many, or -1 if the IPA can't be read.
extern "C" int czsign_list_extensions(const char *ipa, char **out) {
    *out = nullptr;
    auto index = ZipIndex::Open(ipa);
    if (!index) return -1;
    std::set<string> found;
    for (const ZipEntry &entry : index->entries) {
        // PlugIns/Y.appex/... or Extensions/Y.appex/..., with Y.appex directly inside.
        if (index->apps == 0 || !isExtension(*index, entry.name)) continue;
        size_t start = index->app.size(), slash = entry.name.find('/', entry.name.find('/', start) + 1);
        if (slash == string::npos || entry.name.compare(slash - 6, 6, ".appex") != 0) continue;
        found.insert(entry.name.substr(start, slash - start));
    }
    string joined;
    for (const string &f : found) joined += f + "\n";
    *out = strdup(joined.c_str());
    return (int)found.size();
}

extern "C" int czsign_biggest_file_timing(double *read, double *inflate, double *wait) {
    *read = g_biggest.read;
    *inflate = g_biggest.inflate;
    *wait = g_biggest.wait;
    return g_biggest.apple ? 1 : 0;
}

extern "C" void czsign_unpack_phases(double *folders, double *files) {
    *folders = g_phases[0];
    *files = g_phases[1];
}
