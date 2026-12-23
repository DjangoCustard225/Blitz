#include "archive.h"
#include "vfs.h"
#include "parallel.h"
#include "zipindex.h"
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <algorithm>
#include <ctime>
#include <cerrno>
#include <cstring>
#include <unordered_map>

#if defined(ZSIGN_SYSTEM_MINIZIP_NG)
#include <zip.h>
#include <unzip.h>
#elif defined(ZSIGN_SYSTEM_MINIZIP)
#include <minizip/zip.h>
#include <minizip/unzip.h>
#else
#include "third-party/minizip/zip.h"
#include "third-party/minizip/unzip.h"
#endif

void Zip::GetModificationTime(const char* path, void* zfi)
{
	zip_fileinfo* zi = (zip_fileinfo*)zfi;
	struct stat st = { 0 };
	memset(zi, 0, sizeof(zip_fileinfo));
	if (0 == stat(path, &st)) {
		struct tm tm = { 0 };
		localtime_r(&st.st_mtime, &tm);
		zi->tmz_date.tm_sec = tm.tm_sec;
		zi->tmz_date.tm_min = tm.tm_min;
		zi->tmz_date.tm_hour = tm.tm_hour;
		zi->tmz_date.tm_mday = tm.tm_mday;
		zi->tmz_date.tm_mon = tm.tm_mon;
		zi->tmz_date.tm_year = tm.tm_year + 1900;
	}
}

bool Zip::_WriteFileToZip(void* hZip, const string& strFile, const string& strRelativePath, int zip_level)
{
	FILE* fp = NULL;
	_fopen64(fp, strFile.c_str(), "rb");
	if (NULL == fp) {
		ZLog::ErrorV(">>> Zip: Failed to open file: %s\n", strFile.c_str());
		return false;
	}

	zip_fileinfo zi = { 0 };
	GetModificationTime(strFile.c_str(), &zi);
	if (ZIP_OK != zipOpenNewFileInZip3_64(hZip, strRelativePath.c_str(), &zi, NULL, 0, NULL, 0, NULL, (0 == zip_level) ? 0 : Z_DEFLATED, zip_level, 0, -MAX_WBITS, DEF_MEM_LEVEL, 0, NULL, 0, 0)) {
		fclose(fp);
		ZLog::ErrorV(">>> Zip: Failed to add file to zip: %s\n", strRelativePath.c_str());
		return false;
	}

	// Blitz: level 0 stores entries as they are (no deflate pass), read in 1 MB pieces.
	bool bRet = true;
	static thread_local vector<char> buffer(1 << 20);
	size_t bytes_read = fread(buffer.data(), 1, buffer.size(), fp);
	while (bytes_read > 0) {
		if (zipWriteInFileInZip(hZip, buffer.data(), (uint32_t)bytes_read) < 0) {
			bRet = false;
			break;
		}
		bytes_read = fread(buffer.data(), 1, buffer.size(), fp);
	}

	zipCloseFileInZip(hZip);
	fclose(fp);
	return bRet;
}

bool Zip::_CreateFolderToZip(void* hZip, const string& strFolder, const string& strRelativePath, int zip_level)
{
	zip_fileinfo zi = { 0 };
	GetModificationTime(strFolder.c_str(), &zi);
	if (ZIP_OK != zipOpenNewFileInZip3_64(hZip, strRelativePath.c_str(), &zi, NULL, 0, NULL, 0, NULL, Z_DEFLATED, zip_level, 0, -MAX_WBITS, DEF_MEM_LEVEL, 0, NULL, 0, 0)) {
		ZLog::ErrorV(">>> Zip: Failed to create folder to zip: %s\n", strRelativePath.c_str());
		return false;
	}
	zipCloseFileInZip(hZip);
	return true;
}

// Blitz: a modification time no write can produce. Unpacked files get it, and any
// write (or writable mapping, see ZFile::MapFile) replaces it with the current time.
static const struct timespec kUnpacked = { 1000000000, 123456789 };

void Zip::MarkUnpacked(int fd)
{
	struct timespec times[2] = { kUnpacked, kUnpacked };
	futimens(fd, times);
}

static bool IsUnpacked(const struct stat& st)
{
#if defined(__APPLE__)
	return st.st_mtimespec.tv_sec == kUnpacked.tv_sec && st.st_mtimespec.tv_nsec == kUnpacked.tv_nsec;
#else
	return st.st_mtim.tv_sec == kUnpacked.tv_sec && st.st_mtim.tv_nsec == kUnpacked.tv_nsec;
#endif
}

struct SourceEntry {
	unz64_file_pos pos;
	unz_file_info64 info;
};

// Blitz: a packer that writes the zip itself. Unchanged entries are copied from the source
// IPA as raw compressed bytes with large pread/write calls (minizip's raw copy goes through
// 16 KB reads and two byte-by-byte loops), changed files are streamed in with their CRC.
// Only plain zips: returns -1 (use the minizip packer) for anything needing zip64.
namespace {

struct FastEntry {
	string name;
	uint16_t madeBy = 20, needed = 10, flags = 0, method = 0, internal = 0;
	uint32_t dosDate = 0, crc = 0, external = 0;
	uint64_t csize = 0, usize = 0, offset = 0;
};

uint32_t DosDate(time_t t)
{
	struct tm tm = { 0 };
	localtime_r(&t, &tm);
	if (tm.tm_year < 80) return (1 << 21) | (1 << 16); // 1980-01-01
	return ((uint32_t)(tm.tm_year - 80) << 25) | ((uint32_t)(tm.tm_mon + 1) << 21) | ((uint32_t)tm.tm_mday << 16) |
		   ((uint32_t)tm.tm_hour << 11) | ((uint32_t)tm.tm_min << 5) | ((uint32_t)tm.tm_sec >> 1);
}

uint16_t NameFlags(const string& name)
{
	for (unsigned char c : name) {
		if (c >= 0x80) return 1 << 11; // UTF-8 name
	}
	return 0;
}

} // namespace

// The finished zip, described instead of written: header bytes in memory, then ranges of
// the source IPA or of files on disk, in order. Reading it gives the same bytes the file would hold.
struct ZipPlan {
	struct Piece {
		uint64_t at = 0, length = 0, from = 0;
		int kind = 0; // 0: mem, 1: source IPA, 2: files[file]
		uint32_t file = 0;
	};
	int source = -1;
	vector<uint8_t> mem;
	vector<string> files;
	vector<Piece> pieces;
	uint64_t size = 0;

	void bytes(const void* data, size_t n)
	{
		if (pieces.empty() || pieces.back().kind != 0) {
			Piece p;
			p.at = size;
			p.from = mem.size();
			pieces.push_back(p);
		}
		mem.insert(mem.end(), (const uint8_t*)data, (const uint8_t*)data + n);
		pieces.back().length += n;
		size += n;
	}
	void range(int kind, uint64_t from, uint64_t length, uint32_t file = 0)
	{
		if (length == 0) return;
		Piece p;
		p.at = size;
		p.length = length;
		p.from = from;
		p.kind = kind;
		p.file = file;
		pieces.push_back(p);
		size += length;
	}
	void u16(uint16_t v) { uint8_t b[2] = { (uint8_t)v, (uint8_t)(v >> 8) }; bytes(b, 2); }
	void u32(uint32_t v) { uint8_t b[4] = { (uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16), (uint8_t)(v >> 24) }; bytes(b, 4); }
	void local(const FastEntry& e)
	{
		u32(0x04034b50); u16(e.needed); u16(e.flags); u16(e.method); u32(e.dosDate);
		u32(e.crc); u32((uint32_t)e.csize); u32((uint32_t)e.usize);
		u16((uint16_t)e.name.size()); u16(0);
		bytes(e.name.data(), e.name.size());
	}
	void central(const FastEntry& e)
	{
		u32(0x02014b50); u16(e.madeBy); u16(e.needed); u16(e.flags); u16(e.method); u32(e.dosDate);
		u32(e.crc); u32((uint32_t)e.csize); u32((uint32_t)e.usize);
		u16((uint16_t)e.name.size()); u16(0); u16(0); u16(0); u16(e.internal); u32(e.external); u32((uint32_t)e.offset);
		bytes(e.name.data(), e.name.size());
	}
	~ZipPlan()
	{
		if (source >= 0) close(source);
	}
};

// status: 1 planned, 0 failed, -1 this zip needs zip64 or similar (use minizip instead).
ZipPlan* Zip::Plan(const string& strFolder, const string& strSourceZip, int& status)
{
	status = 0;
	shared_ptr<const ZipIndex> sources = ZipIndex::Open(strSourceZip);
	if (!sources) {
		status = -1;
		return NULL;
	}

	// What goes in, in order, and whether a plain zip can hold it.
	struct Item {
		string path, name;
		bool folder;
		const ZipEntry* source; // copy raw from here, or store the file on disk
		uint64_t size;
		time_t mtime;
		uint32_t crc;
	};
	vector<Item> items;
	uint64_t total = 0;
	bool bPlain = true;
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		Item item{ strPath, strPath.substr(strFolder.size() + 1), bFolder, NULL, 0, 0, 0 };
		if (bFolder) {
			item.name += "/";
		} else {
			const ZipEntry* source = sources->find(item.name);
			struct stat st = { 0 };
			if (ZVirtual::Has(strPath)) {
				if (NULL == source) {
					bPlain = false;
					return true;
				}
				item.source = source;
			} else if (0 != stat(strPath.c_str(), &st)) {
				bPlain = false;
				return true;
			} else if (NULL != source && IsUnpacked(st) && (uint64_t)st.st_size == source->usize) {
				item.source = source;
			} else {
				item.size = (uint64_t)st.st_size;
				item.mtime = st.st_mtime;
			}
			if (item.source) {
				if ((source->flags & 1) || source->csize >= 0xffffffffULL || source->usize >= 0xffffffffULL) {
					bPlain = false; // encrypted or zip64: leave it to minizip
					return true;
				}
				item.size = source->csize;
			}
		}
		total += item.size + 2 * (item.name.size() + 46);
		items.push_back(item);
		return false;
	});
	if (!bPlain || items.size() >= 0xffff || total >= 0xfff00000ULL) {
		status = -1;
		return NULL;
	}

	ZipPlan* plan = new ZipPlan();
	plan->source = open(strSourceZip.c_str(), O_RDONLY);
	if (plan->source < 0) {
		delete plan;
		return NULL;
	}

	// Files changed by signing are stored, so they need a CRC: work it out in pieces on every
	// core, and join the pieces up.
	struct Piece {
		size_t item;
		uint64_t at, size;
		uLong crc;
	};
	vector<Piece> pieces;
	const uint64_t uPiece = 4 << 20;
	for (size_t i = 0; i < items.size(); i++) {
		if (items[i].folder || items[i].source) continue;
		for (uint64_t at = 0; at < items[i].size; at += uPiece) {
			pieces.push_back({ i, at, std::min(uPiece, items[i].size - at), 0 });
		}
	}
	bool bRead = ParallelFor(pieces.size(), [&](size_t i) {
		static thread_local vector<uint8_t> buffer;
		Piece& piece = pieces[i];
		buffer.resize((size_t)piece.size);
		int fd = open(items[piece.item].path.c_str(), O_RDONLY);
		bool ok = fd >= 0 && PreadAll(fd, buffer.data(), buffer.size(), piece.at);
		if (fd >= 0) close(fd);
		piece.crc = crc32(0, buffer.data(), (uInt)buffer.size());
		return ok;
	});
	if (!bRead) {
		delete plan;
		return NULL;
	}
	for (const Piece& piece : pieces) {
		Item& item = items[piece.item];
		item.crc = (uint32_t)crc32_combine(item.crc, piece.crc, (z_off_t)piece.size);
	}

	vector<FastEntry> written;
	written.reserve(items.size());
	for (const Item& item : items) {
		FastEntry e;
		e.name = item.name;
		e.offset = plan->size;
		if (item.folder) {
			e.dosDate = DosDate(time(NULL));
			e.external = 0x10; // directory
			e.flags = NameFlags(e.name);
			plan->local(e);
		} else if (item.source) {
			const ZipEntry& from = *item.source;
			uint64_t data = sources->dataOffset(plan->source, from);
			if (0 == data) {
				delete plan;
				return NULL;
			}
			e.madeBy = from.madeBy;
			e.needed = from.needed;
			e.flags = (uint16_t)(from.flags & ~0x0008); // sizes are in the header, no data descriptor
			e.method = from.method;
			e.dosDate = from.dosDate;
			e.crc = from.crc;
			e.csize = from.csize;
			e.usize = from.usize;
			e.internal = from.internal;
			e.external = from.external;
			plan->local(e);
			plan->range(1, data, e.csize);
		} else {
			e.flags = NameFlags(e.name);
			e.dosDate = DosDate(item.mtime);
			e.csize = e.usize = item.size;
			e.crc = item.crc;
			plan->local(e);
			plan->files.push_back(item.path);
			plan->range(2, 0, item.size, (uint32_t)(plan->files.size() - 1));
		}
		written.push_back(e);
	}
	uint64_t start = plan->size;
	for (const FastEntry& e : written) plan->central(e);
	uint64_t size = plan->size - start;
	plan->u32(0x06054b50); plan->u16(0); plan->u16(0);
	plan->u16((uint16_t)written.size()); plan->u16((uint16_t)written.size());
	plan->u32((uint32_t)size); plan->u32((uint32_t)start); plan->u16(0);
	if (plan->size >= 0xffffffffULL) {
		delete plan;
		status = -1;
		return NULL;
	}
	status = 1;
	return plan;
}

uint64_t Zip::PlanSize(const ZipPlan* plan)
{
	return plan->size;
}

int64_t Zip::PlanRead(const ZipPlan* plan, uint64_t offset, void* out, size_t length)
{
	if (offset >= plan->size) return 0;
	length = (size_t)std::min<uint64_t>(length, plan->size - offset);
	auto it = std::upper_bound(plan->pieces.begin(), plan->pieces.end(), offset,
							   [](uint64_t at, const ZipPlan::Piece& p) { return at < p.at; });
	--it; // the piece holding offset
	uint8_t* p = (uint8_t*)out;
	size_t done = 0;
	for (; done < length && it != plan->pieces.end(); ++it) {
		uint64_t skip = offset + done - it->at;
		size_t n = (size_t)std::min<uint64_t>(it->length - skip, length - done);
		bool ok = true;
		if (it->kind == 0) {
			memcpy(p + done, plan->mem.data() + it->from + skip, n);
		} else if (it->kind == 1) {
			ok = PreadAll(plan->source, p + done, n, it->from + skip);
		} else {
			int fd = open(plan->files[it->file].c_str(), O_RDONLY);
			ok = fd >= 0 && PreadAll(fd, p + done, n, it->from + skip);
			if (fd >= 0) close(fd);
		}
		if (!ok) return -1;
		done += n;
	}
	return (int64_t)done;
}

void Zip::PlanFree(ZipPlan* plan)
{
	delete plan;
}

bool Zip::ArchiveReusing(const string& strFolder, const string& strZipFile, const string& strSourceZip)
{
	unzFile src = unzOpen64(strSourceZip.c_str());
	if (!src) return false;
	unordered_map<string, SourceEntry> entries;
	for (int s = unzGoToFirstFile(src); s == UNZ_OK; s = unzGoToNextFile(src)) {
		SourceEntry e;
		char name[PATH_MAX] = { 0 };
		if (UNZ_OK != unzGetCurrentFileInfo64(src, &e.info, name, sizeof(name) - 1, NULL, 0, NULL, 0)) break;
		unzGetFilePos64(src, &e.pos);
		entries[name] = e;
	}

	zipFile zf = zipOpen64(strZipFile.c_str(), 0);
	if (!zf) {
		unzClose(src);
		return false;
	}
	vector<char> buffer(1 << 20);
	bool bRet = true;
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		string strRelativePath = strPath.substr(strFolder.size() + 1);
		if (bFolder) {
			bRet = _CreateFolderToZip(zf, strPath, strRelativePath + "/", 0);
			return !bRet;
		}
		struct stat st = { 0 };
		auto it = entries.find(strRelativePath);
		bool bVirtual = ZVirtual::Has(strPath); // never written out, so unchanged
		if (bVirtual && it == entries.end()) {
			bRet = false;
			return true;
		}
		if (!bVirtual && (it == entries.end() || 0 != stat(strPath.c_str(), &st) || !IsUnpacked(st) ||
			(uint64_t)st.st_size != it->second.info.uncompressed_size)) {
			bRet = _WriteFileToZip(zf, strPath, strRelativePath, 0);
			return !bRet;
		}
		// Unchanged: copy the compressed bytes and the original CRC across.
		const unz_file_info64& info = it->second.info;
		int method = 0, level = 0;
		if (UNZ_OK != unzGoToFilePos64(src, &it->second.pos) || UNZ_OK != unzOpenCurrentFile2(src, &method, &level, 1)) {
			bRet = false;
			return true;
		}
		zip_fileinfo zi = { 0 };
		zi.dosDate = info.dosDate;
		zi.internal_fa = info.internal_fa;
		zi.external_fa = info.external_fa;
		if (ZIP_OK != zipOpenNewFileInZip2_64(zf, strRelativePath.c_str(), &zi, NULL, 0, NULL, 0, NULL, method, level, 1,
											  info.uncompressed_size >= 0xffffffff)) {
			unzCloseCurrentFile(src);
			bRet = false;
			return true;
		}
		uint64_t copied = 0;
		int read = 0;
		while ((read = unzReadCurrentFile(src, buffer.data(), (unsigned)buffer.size())) > 0) {
			if (ZIP_OK != zipWriteInFileInZip(zf, buffer.data(), (unsigned)read)) {
				read = -1;
				break;
			}
			copied += (uint64_t)read;
		}
		unzCloseCurrentFile(src);
		zipCloseFileInZipRaw64(zf, info.uncompressed_size, info.crc);
		bRet = read == 0 && copied == info.compressed_size;
		return !bRet;
	});
	zipClose(zf, NULL);
	unzClose(src);
	return bRet;
}

