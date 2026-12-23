#include "zipindex.h"
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>

namespace {

uint16_t u16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
uint32_t u32(const uint8_t *p) { return (uint32_t)u16(p) | (uint32_t)u16(p + 2) << 16; }
uint64_t u64(const uint8_t *p) { return (uint64_t)u32(p) | (uint64_t)u32(p + 4) << 32; }

/// What tells one version of a file from another.
struct Identity {
    std::string path;
    uint64_t device = 0, inode = 0, size = 0;
    int64_t seconds = 0, nanoseconds = 0;

    bool operator==(const Identity &o) const {
        return path == o.path && device == o.device && inode == o.inode && size == o.size &&
               seconds == o.seconds && nanoseconds == o.nanoseconds;
    }
};

std::mutex g_lock;
Identity g_identity;
std::shared_ptr<const ZipIndex> g_last;

} // namespace

bool PreadAll(int fd, void *data, size_t n, uint64_t at) {
    uint8_t *p = (uint8_t *)data;
    while (n > 0) {
        ssize_t got = pread(fd, p, n, (off_t)at);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return false;
        p += got;
        n -= (size_t)got;
        at += (uint64_t)got;
    }
    return true;
}

size_t LocalHeaderSize(const uint8_t header[30]) {
    return u32(header) == 0x04034b50 ? 30 + (size_t)u16(header + 26) + u16(header + 28) : 0;
}

std::shared_ptr<const ZipIndex> ZipIndex::Open(const std::string &path) {
    int fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) return nullptr;
    struct stat st = {};
    if (0 != fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        close(fd);
        return nullptr;
    }
    Identity identity{path, (uint64_t)st.st_dev, (uint64_t)st.st_ino, (uint64_t)st.st_size,
#ifdef __APPLE__
                      (int64_t)st.st_mtimespec.tv_sec, (int64_t)st.st_mtimespec.tv_nsec};
#else
                      (int64_t)st.st_mtim.tv_sec, (int64_t)st.st_mtim.tv_nsec};
#endif
    // Held while parsing, so callers starting together share one pass.
    std::lock_guard<std::mutex> lock(g_lock);
    if (!g_last || !(g_identity == identity)) {
        auto made = std::make_shared<ZipIndex>();
        if (made->parse(fd, identity.size)) {
            g_last = made;
            g_identity = identity;
        } else {
            g_last = nullptr;
        }
    }
    close(fd);
    return g_last;
}

bool ZipIndex::parse(int fd, uint64_t size) {
    // The end record sits in the last 22 bytes, or earlier if a comment follows it.
    if (size < 22) return false;
    std::vector<uint8_t> tail((size_t)std::min<uint64_t>(size, 22 + 0xffff));
    uint64_t tailAt = size - tail.size();
    if (!PreadAll(fd, tail.data(), tail.size(), tailAt)) return false;
    size_t end = tail.size() - 22;
    while (u32(&tail[end]) != 0x06054b50 || end + 22 + u16(&tail[end + 20]) > tail.size()) {
        if (end-- == 0) return false;
    }
    uint64_t count = u16(&tail[end + 10]), length = u32(&tail[end + 12]), start = u32(&tail[end + 16]);
    uint64_t directoryEnd = tailAt + end;
    if (count == 0xffff || length == 0xffffffff || start == 0xffffffff) {
        uint8_t locator[20], record[56];
        if (directoryEnd >= 20 && PreadAll(fd, locator, 20, directoryEnd - 20) && u32(locator) == 0x07064b50) {
            uint64_t at = u64(locator + 8);
            if (at > size - 56 || !PreadAll(fd, record, 56, at) || u32(record) != 0x06064b50) return false;
            count = u64(record + 32);
            length = u64(record + 40);
            start = u64(record + 48);
            directoryEnd = at;
        }
    }
    // Bytes put in front of the zip shift every offset in it.
    if (length > directoryEnd || start > directoryEnd - length) return false;
    uint64_t shift = directoryEnd - length - start;

    std::vector<uint8_t> directory((size_t)length);
    if (!PreadAll(fd, directory.data(), directory.size(), start + shift)) return false;
    entries.reserve((size_t)std::min<uint64_t>(count, length / 46));
    for (size_t at = 0; at + 46 <= directory.size() && u32(&directory[at]) == 0x02014b50;) {
        const uint8_t *p = &directory[at];
        size_t name = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32);
        if (at + 46 + name + extra + comment > directory.size()) return false;
        ZipEntry e;
        e.madeBy = u16(p + 4);
        e.needed = u16(p + 6);
        e.flags = u16(p + 8);
        e.method = u16(p + 10);
        e.dosDate = u32(p + 12);
        e.crc = u32(p + 16);
        e.csize = u32(p + 20);
        e.usize = u32(p + 24);
        e.internal = u16(p + 36);
        e.external = u32(p + 38);
        e.header = u32(p + 42);
        e.name.assign((const char *)p + 46, name);
        if (e.name.find('\0') != std::string::npos) return false;
        // Sizes too big for the record are in the zip64 extra field, in this order.
        const uint8_t *x = p + 46 + name, *xEnd = x + extra;
        while (x + 4 <= xEnd) {
            const uint8_t *field = x + 4, *fieldEnd = field + u16(x + 2);
            if (fieldEnd > xEnd) break;
            if (u16(x) == 1) {
                for (uint64_t *value : {&e.usize, &e.csize, &e.header}) {
                    if (*value != 0xffffffff) continue;
                    if (field + 8 > fieldEnd) return false;
                    *value = u64(field);
                    field += 8;
                }
            }
            x = fieldEnd;
        }
        e.header += shift;
        if (e.header >= size || e.csize > size - e.header) return false;
        at += 46 + name + extra + comment;

        // Payload/X.app/..., with X.app directly under Payload.
        size_t slash = e.name.find('/', 8);
        if (e.name.compare(0, 8, "Payload/") == 0 && slash != std::string::npos && slash >= 12 &&
            e.name.compare(slash - 4, 4, ".app") == 0 && (apps == 0 || e.name.compare(0, app.size(), app) != 0)) {
            if (apps++ == 0) app = e.name.substr(0, slash + 1);
        }
        names[e.name] = entries.size();
        entries.push_back(std::move(e));
    }
    if (entries.size() < count) return false;
    offsets.reset(new std::atomic<uint64_t>[entries.size()]());
    return true;
}

const ZipEntry *ZipIndex::find(const std::string &name) const {
    auto it = names.find(name);
    return it == names.end() ? nullptr : &entries[it->second];
}

void ZipIndex::setDataOffset(const ZipEntry &entry, uint64_t offset) const {
    offsets[(size_t)(&entry - entries.data())].store(offset, std::memory_order_relaxed);
}

uint64_t ZipIndex::dataOffset(int fd, const ZipEntry &entry) const {
    uint64_t known = offsets[(size_t)(&entry - entries.data())].load(std::memory_order_relaxed);
    if (known) return known;
    uint8_t header[30];
    if (!PreadAll(fd, header, sizeof(header), entry.header)) return 0;
    size_t skip = LocalHeaderSize(header);
    if (!skip) return 0;
    setDataOffset(entry, entry.header + skip);
    return entry.header + skip;
}
