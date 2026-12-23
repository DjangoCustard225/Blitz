#pragma once
// The contents list of a zip, read once and shared: listing extensions, reading Info.plist and
// the icon, unpacking and planning the signed IPA all look things up here instead of each
// walking the file again.
#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

struct ZipEntry {
    std::string name;
    uint64_t header = 0; // where its local header starts
    uint64_t csize = 0, usize = 0;
    uint32_t crc = 0, dosDate = 0, external = 0;
    uint16_t madeBy = 0, needed = 0, flags = 0, method = 0, internal = 0;
};

class ZipIndex {
public:
    /// The index of the zip at `path`, or null if it can't be read. The last one is kept (never
    /// the file itself, so a deleted IPA frees its space) and reused while the file is unchanged.
    static std::shared_ptr<const ZipIndex> Open(const std::string &path);

    std::vector<ZipEntry> entries;
    /// "Payload/Name.app/" of the first app, and how many different apps there are.
    std::string app;
    int apps = 0;

    const ZipEntry *find(const std::string &name) const;

    /// Where an entry's compressed bytes start (its local header has to be read to know), or 0
    /// on error. Remembered; safe from several threads.
    uint64_t dataOffset(int fd, const ZipEntry &entry) const;
    void setDataOffset(const ZipEntry &entry, uint64_t offset) const;

private:
    bool parse(int fd, uint64_t size);
    std::unordered_map<std::string, size_t> names;
    std::unique_ptr<std::atomic<uint64_t>[]> offsets;
};

/// Reads exactly `n` bytes at `at`.
bool PreadAll(int fd, void *data, size_t n, uint64_t at);

/// The length of a local header with its name and extra field, or 0 if it isn't one.
size_t LocalHeaderSize(const uint8_t header[30]);
