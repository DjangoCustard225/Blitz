#include "archive.h"
#include "vfs.h"
#include <sys/stat.h>
#ifndef _WIN32
#include <fcntl.h>
#include <unistd.h>
#endif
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
#ifdef _WIN32
		struct tm tm = { 0 };
		localtime_s(&tm, &st.st_mtime);
		zi->tmz_date.tm_sec = tm.tm_sec;
		zi->tmz_date.tm_min = tm.tm_min;
		zi->tmz_date.tm_hour = tm.tm_hour;
		zi->tmz_date.tm_mday = tm.tm_mday;
		zi->tmz_date.tm_mon = tm.tm_mon;
		zi->tmz_date.tm_year = tm.tm_year + 1900;
#else
		struct tm tm = { 0 };
		localtime_r(&st.st_mtime, &tm);
		zi->tmz_date.tm_sec = tm.tm_sec;
		zi->tmz_date.tm_min = tm.tm_min;
		zi->tmz_date.tm_hour = tm.tm_hour;
		zi->tmz_date.tm_mday = tm.tm_mday;
		zi->tmz_date.tm_mon = tm.tm_mon;
		zi->tmz_date.tm_year = tm.tm_year + 1900;
#endif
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

	// Autosign: level 0 stores entries as they are (no deflate pass), read in 1 MB pieces.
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

bool Zip::Archive(const string& strFolder, const string& strZipFile, int nZipLevel)
{
	 if (nZipLevel < 0 || nZipLevel > 9) {
		ZLog::ErrorV(">>> Zip: Invalid compression level: %d\n", nZipLevel);
        return false;
    }
    
    zipFile zf = zipOpen64(strZipFile.c_str(), 0);
    if (!zf) {
		ZLog::ErrorV(">>> Zip: Failed to create zip file: %s\n", strZipFile.c_str());
        return false;
    }

	bool bRet = true;
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		string strRelativePath = strPath.substr(strFolder.size() + 1);
		ZUtil::StringReplace(strRelativePath, "\\", "/");

#ifdef _WIN32
		iconv ic;
		strRelativePath = ic.A2U8(strRelativePath);
#endif

		if (bFolder) {
			strRelativePath += "/";
			if (!_CreateFolderToZip(zf, strPath, strRelativePath, nZipLevel)) {
				bRet = false;
				return true;
			}
		} else {
			if (!_WriteFileToZip(zf, strPath, strRelativePath, nZipLevel)) {
				bRet = false;
				return true;
			}
		}
		return false;
	});

    zipClose(zf, NULL);
	return bRet;
}

// Autosign: a modification time no write can produce. Unpacked files get it, and any
// write (or writable mapping, see ZFile::MapFile) replaces it with the current time.
static const struct timespec kUnpacked = { 1000000000, 123456789 };

void Zip::MarkUnpacked(int fd)
{
#ifndef _WIN32
	struct timespec times[2] = { kUnpacked, kUnpacked };
	futimens(fd, times);
#endif
}

static bool IsUnpacked(const struct stat& st)
{
#if defined(__APPLE__)
	return st.st_mtimespec.tv_sec == kUnpacked.tv_sec && st.st_mtimespec.tv_nsec == kUnpacked.tv_nsec;
#elif defined(_WIN32)
	return false;
#else
	return st.st_mtim.tv_sec == kUnpacked.tv_sec && st.st_mtim.tv_nsec == kUnpacked.tv_nsec;
#endif
}

struct SourceEntry {
	unz64_file_pos pos;
	unz_file_info64 info;
};

#ifndef _WIN32
// Autosign: a packer that writes the zip itself. Unchanged entries are copied from the source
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

bool WriteAll(int fd, const uint8_t* p, size_t n)
{
	while (n > 0) {
		ssize_t w = write(fd, p, n);
		if (w < 0 && errno == EINTR) continue;
		if (w <= 0) return false;
		p += w;
		n -= (size_t)w;
	}
	return true;
}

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

struct FastSource {
	unz_file_info64 info;
	uint64_t data = 0; // where the compressed bytes start
};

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

static bool PreadAll(int fd, uint8_t* p, size_t n, uint64_t at)
{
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

// status: 1 planned, 0 failed, -1 this zip needs zip64 or similar (use minizip instead).
ZipPlan* Zip::Plan(const string& strFolder, const string& strSourceZip, int& status)
{
	status = 0;
	// The source's entries and where each one's data starts.
	unzFile src = unzOpen64(strSourceZip.c_str());
	if (!src) return NULL;
	unordered_map<string, FastSource> sources;
	bool bListed = true;
	for (int s = unzGoToFirstFile(src); s == UNZ_OK; s = unzGoToNextFile(src)) {
		FastSource e;
		char name[PATH_MAX] = { 0 };
		if (UNZ_OK != unzGetCurrentFileInfo64(src, &e.info, name, sizeof(name) - 1, NULL, 0, NULL, 0) ||
			UNZ_OK != unzOpenCurrentFile2(src, NULL, NULL, 1)) {
			bListed = false;
			break;
		}
		e.data = unzGetCurrentFileZStreamPos64(src);
		unzCloseCurrentFile(src);
		sources[name] = e;
	}
	unzClose(src);
	if (!bListed) {
		status = -1;
		return NULL;
	}

	// What goes in, in order, and whether a plain zip can hold it.
	struct Item {
		string path, name;
		bool folder;
		const FastSource* source; // copy raw from here, or store the file on disk
		uint64_t size;
		time_t mtime;
	};
	vector<Item> items;
	uint64_t total = 0;
	bool bPlain = true;
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		Item item{ strPath, strPath.substr(strFolder.size() + 1), bFolder, NULL, 0, 0 };
		if (bFolder) {
			item.name += "/";
		} else {
			auto it = sources.find(item.name);
			struct stat st = { 0 };
			if (ZVirtual::Has(strPath)) {
				if (it == sources.end()) {
					bPlain = false;
					return true;
				}
				item.source = &it->second;
			} else if (0 != stat(strPath.c_str(), &st)) {
				bPlain = false;
				return true;
			} else if (it != sources.end() && IsUnpacked(st) && (uint64_t)st.st_size == it->second.info.uncompressed_size) {
				item.source = &it->second;
			} else {
				item.size = (uint64_t)st.st_size;
				item.mtime = st.st_mtime;
			}
			if (item.source) {
				const unz_file_info64& info = item.source->info;
				if ((info.flag & 1) || info.compressed_size >= 0xffffffffULL || info.uncompressed_size >= 0xffffffffULL) {
					bPlain = false; // encrypted or zip64: leave it to minizip
					return true;
				}
				item.size = info.compressed_size;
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
	vector<FastEntry> written;
	written.reserve(items.size());
	vector<uint8_t> buffer;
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
			const unz_file_info64& info = item.source->info;
			e.madeBy = (uint16_t)info.version;
			e.needed = (uint16_t)info.version_needed;
			e.flags = (uint16_t)(info.flag & ~0x0008); // sizes are in the header, no data descriptor
			e.method = (uint16_t)info.compression_method;
			e.dosDate = (uint32_t)info.dosDate;
			e.crc = (uint32_t)info.crc;
			e.csize = info.compressed_size;
			e.usize = info.uncompressed_size;
			e.internal = (uint16_t)info.internal_fa;
			e.external = (uint32_t)info.external_fa;
			plan->local(e);
			plan->range(1, item.source->data, e.csize);
		} else {
			// Changed by signing: stored, with its CRC worked out now.
			if (buffer.empty()) buffer.resize(4 << 20);
			int fd = open(item.path.c_str(), O_RDONLY);
			uLong crc = crc32(0, NULL, 0);
			uint64_t done = 0;
			while (fd >= 0 && done < item.size) {
				ssize_t got = read(fd, buffer.data(), (size_t)std::min<uint64_t>(buffer.size(), item.size - done));
				if (got < 0 && errno == EINTR) continue;
				if (got <= 0) break;
				crc = crc32(crc, buffer.data(), (uInt)got);
				done += (uint64_t)got;
			}
			if (fd >= 0) close(fd);
			if (fd < 0 || done != item.size) {
				delete plan;
				return NULL;
			}
			e.flags = NameFlags(e.name);
			e.dosDate = DosDate(item.mtime);
			e.csize = e.usize = item.size;
			e.crc = (uint32_t)crc;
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

static int FastArchiveReusing(const string& strFolder, const string& strZipFile, const string& strSourceZip)
{
	int status = 0;
	ZipPlan* plan = Zip::Plan(strFolder, strSourceZip, status);
	if (!plan) return status < 0 ? -1 : 0;
	int out = open(strZipFile.c_str(), O_CREAT | O_WRONLY | O_TRUNC, 0644);
	bool bOK = out >= 0;
	vector<uint8_t> buffer(8 << 20);
	for (uint64_t at = 0; bOK && at < plan->size;) {
		int64_t got = Zip::PlanRead(plan, at, buffer.data(), buffer.size());
		bOK = got > 0 && WriteAll(out, buffer.data(), (size_t)got);
		at += got > 0 ? (uint64_t)got : 0;
	}
	if (out >= 0 && 0 != close(out)) bOK = false;
	Zip::PlanFree(plan);
	return bOK ? 1 : 0;
}
#endif

bool Zip::ArchiveReusing(const string& strFolder, const string& strZipFile, const string& strSourceZip)
{
#ifndef _WIN32
	int fast = FastArchiveReusing(strFolder, strZipFile, strSourceZip);
	if (fast >= 0) return fast == 1;
#endif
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

bool Zip::_EnumZipItems(const char* zip_file, enum_zip_items_callback callback)
{
	unzFile uf = unzOpen64(zip_file);
	if (NULL == uf) {
		return false;
	}

	unz_global_info64 gi;
	if (UNZ_OK != unzGetGlobalInfo64(uf, &gi)) {
		unzClose(uf);
		return false;
	}

	bool bRet = true;
	unz_file_info64 fi = { 0 };
	char szPath[PATH_MAX] = { 0 };
	for (uint64_t i = 0; i < gi.number_entry; i++) {
		if (UNZ_OK != unzGetCurrentFileInfo64(uf, &fi, szPath, PATH_MAX, NULL, 0, NULL, 0)) {
			bRet = false;
			break;
		}

		string strPath = szPath;
		ZUtil::StringTrim(strPath);

#ifdef _WIN32
		iconv ic;
		strPath = ic.U82A(strPath);
#endif

		bool bFolder = false;
		if (!strPath.empty() && ('/' == strPath.back())) {
			bFolder = true;
			strPath.pop_back();
		}

		if (strPath.empty()) {
			if (i < gi.number_entry - 1) {
				if (UNZ_OK != unzGoToNextFile(uf)) {
					bRet = false;
					break;
				}
			}
			continue;
		}

		if (NULL != callback) {
			if (!callback(uf, bFolder, strPath)) {
				bRet = false;
				break;
			}
		}

		if (i < gi.number_entry - 1) {
			if (UNZ_OK != unzGoToNextFile(uf)) {
				bRet = false;
				break;
			}
		}
	}

	unzClose(uf);
	return bRet;
}

bool Zip::_ReadFileFromZip(void* hZip, const string& strPath, const string& strRootFolder)
{
	string strFile = strRootFolder + "/" + strPath;
	string strFolder = strFile;
	ZFile::PathRemoveFileSpec(strFolder);
	if (!ZFile::CreateFolder(strFolder.c_str())) {
		return false;
	}

	if (UNZ_OK != unzOpenCurrentFile(hZip)) {
		return false;
	}

	FILE* fp = NULL;
	_fopen64(fp, strFile.c_str(), "wb");
	if (NULL == fp) {
		unzCloseCurrentFile(hZip);
		return false;
	}

	bool bRet = true;
	uint32_t uBufSize = 512 * 1024;
	char* pbuff = (char*)malloc(uBufSize);
	if (NULL != pbuff) {
		int32_t nReaded = unzReadCurrentFile(hZip, pbuff, uBufSize);
		while (nReaded > 0) {
			if ((size_t)nReaded != fwrite(pbuff, 1, (size_t)nReaded, fp)) {
				bRet = false;
				break;
			}
			nReaded = unzReadCurrentFile(hZip, pbuff, uBufSize);
		}
		if (nReaded < 0) {
			bRet = false;
		}
		free(pbuff);
	} else {
		bRet = false;
	}

	fclose(fp);
	unzCloseCurrentFile(hZip);
	return bRet;
}

static bool _IsPathSafe(const string& strPath)
{
	if (strPath.empty()) {
		return false;
	}

	string strNormalized = strPath;
	ZUtil::StringReplace(strNormalized, "\\", "/");
	if (strNormalized[0] == '/' || strNormalized[0] == '\\') {
		return false;
	}
	if (string::npos != strNormalized.find(':')) {
		return false;
	}

	size_t start = 0;
	size_t len = strNormalized.size();
	while (start < len) {
		size_t end = strNormalized.find('/', start);
		if (end == string::npos) {
			end = len;
		}
		size_t compLen = end - start;
		if (compLen == 2 && strNormalized[start] == '.' && strNormalized[start + 1] == '.') {
			return false;
		}
		start = end + 1;
	}
	return true;
}

bool Zip::_Extract(const char* zip_file, const char* output_folder)
{
	return _EnumZipItems(zip_file, [&](unzFile uFile, bool bFolder, const string& strPath) {
		if (!_IsPathSafe(strPath)) {
			ZLog::ErrorV(">>> Zip: Skipping unsafe path: %s\n", strPath.c_str());
			return true;
		}
		if (bFolder) {
			if (!ZFile::CreateFolderV("%s/%s", output_folder, strPath.c_str())) {
				return false;
			}
		} else {
			if (!_ReadFileFromZip(uFile, strPath, output_folder)) {
				return false;
			}
		}
		return true;
	});
}

bool Zip::Extract(const char* zip_file, const char* output_folder)
{
	ZFile::RemoveFolder(output_folder);
	if (!_Extract(zip_file, output_folder)) {
		ZFile::RemoveFolder(output_folder);
		return false;
	}
	return true;
}
