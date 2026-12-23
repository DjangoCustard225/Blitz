#include "sha.h"
#include "vfs.h"
#include "parallel.h"
#ifndef _WIN32
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif
#include <vector>
#include "json.h"
#include <openssl/sha.h>

bool ZSHA::SHA1(uint8_t* data, size_t size, string& strOutput)
{
	strOutput.clear();
	uint8_t hash[20];
	::SHA1(data, size, hash);
	strOutput.append((const char*)hash, 20);
	return true;
}

bool ZSHA::SHA256(uint8_t* data, size_t size, string& strOutput)
{
	strOutput.clear();
	uint8_t hash[32];
	::SHA256(data, size, hash);
	strOutput.append((const char*)hash, 32);
	return true;
}

bool ZSHA::SHA1(const string& strData, string& strOutput)
{
	return ZSHA::SHA1((uint8_t*)strData.data(), strData.size(), strOutput);
}

bool ZSHA::SHA256(const string& strData, string& strOutput)
{
	return ZSHA::SHA256((uint8_t*)strData.data(), strData.size(), strOutput);
}

bool ZSHA::SHA(const string& strData, string& strSHA1, string& strSHA256)
{
	ZSHA::SHA1(strData, strSHA1);
	ZSHA::SHA256(strData, strSHA256);
	return (!strSHA1.empty() && !strSHA256.empty());
}

bool ZSHA::SHA1Text(const string& strData, string& strOutput)
{
	string strSHASum;
	ZSHA::SHA1(strData, strSHASum);

	static const char hex_lower[] = "0123456789abcdef";
	strOutput.clear();
	strOutput.reserve(strSHASum.size() * 2);
	for (size_t i = 0; i < strSHASum.size(); i++) {
		uint8_t c = (uint8_t)strSHASum[i];
		strOutput += hex_lower[c >> 4];
		strOutput += hex_lower[c & 0x0F];
	}
	return (!strOutput.empty());
}

bool ZSHA::SHAFile(const char* szFile, string& strSHA1, string& strSHA256)
{
	strSHA1.clear();
	strSHA256.clear();
	if (ZVirtual::Hashes(szFile, strSHA1, strSHA256)) {
		return true;
	}
#ifndef _WIN32
	// Autosign: small files are cheaper to read than to map (no VM work per file).
	{
		int fd = open(szFile, O_RDONLY);
		if (fd < 0) {
			return false;
		}
		struct stat st = { 0 };
		if (0 == fstat(fd, &st) && st.st_size < (4 << 20)) {
			static thread_local vector<uint8_t> buffer;
			buffer.resize((size_t)st.st_size);
			size_t done = 0;
			while (done < buffer.size()) {
				ssize_t got = pread(fd, buffer.data() + done, buffer.size() - done, (off_t)done);
				if (got <= 0) {
					break;
				}
				done += (size_t)got;
			}
			close(fd);
			if (done != buffer.size()) {
				return false;
			}
			ZSHA::SHA1(buffer.data(), buffer.size(), strSHA1);
			ZSHA::SHA256(buffer.data(), buffer.size(), strSHA256);
			return (!strSHA1.empty() && !strSHA256.empty());
		}
		close(fd);
	}
#endif
	size_t sSize = 0;
	uint8_t* pBase = (uint8_t*)ZFile::MapFile(szFile, 0, 0, &sSize, true);
	if (NULL == pBase) { // an empty file can't be mapped, but an unreadable one must not hash as empty
		string strData;
		return ZFile::ReadFile(szFile, strData) && ZSHA::SHA(strData, strSHA1, strSHA256);
	}
	// Autosign: neither digest can be split, but the two can run side by side.
	ParallelFor(2, [&](size_t i) {
		return 0 == i ? ZSHA::SHA256(pBase, sSize, strSHA256) : ZSHA::SHA1(pBase, sSize, strSHA1);
	});
	if (NULL != pBase && sSize > 0) {
		ZFile::UnmapFile(pBase, sSize);
	}
	return (!strSHA1.empty() && !strSHA256.empty());
}

bool ZSHA::SHABase64(const string& strData, string& strSHA1Base64, string& strSHA256Base64)
{
	jbase64 b64;
	string strSHA1;
	string strSHA256;
	SHA(strData, strSHA1, strSHA256);
	strSHA1Base64 = b64.encode(strSHA1);
	strSHA256Base64 = b64.encode(strSHA256);
	return (!strSHA1Base64.empty() && !strSHA256Base64.empty());
}

bool ZSHA::SHABase64File(const char* szFile, string& strSHA1Base64, string& strSHA256Base64)
{
	jbase64 b64;
	string strSHA1;
	string strSHA256;
	if (!SHAFile(szFile, strSHA1, strSHA256)) {
		return false;
	}
	strSHA1Base64 = b64.encode(strSHA1);
	strSHA256Base64 = b64.encode(strSHA256);
	return (!strSHA1Base64.empty() && !strSHA256Base64.empty());
}

void ZSHA::Print(const char* prefix, const uint8_t* hash, uint32_t size, const char* suffix)
{
	ZLog::PrintV("%s", prefix);
	for (uint32_t i = 0; i < size; i++) {
		ZLog::PrintV("%02x", hash[i]);
	}
	ZLog::PrintV("%s", suffix);
}

void ZSHA::Print(const char* prefix, const string& strSHASum, const char* suffix)
{
	Print(prefix, (const uint8_t*)strSHASum.data(), (uint32_t)strSHASum.size(), suffix);
}

void ZSHA::PrintData1(const char* prefix, const string& strData, const char* suffix)
{
	string strSHASum;
	ZSHA::SHA1(strData, strSHASum);
	Print(prefix, strSHASum, suffix);
}

void ZSHA::PrintData1(const char* prefix, uint8_t* data, size_t size, const char* suffix)
{
	string strSHASum;
	ZSHA::SHA1(data, size, strSHASum);
	Print(prefix, strSHASum, suffix);
}

void ZSHA::PrintData256(const char* prefix, const string& strData, const char* suffix)
{
	string strSHASum;
	ZSHA::SHA256(strData, strSHASum);
	Print(prefix, strSHASum, suffix);
}

void ZSHA::PrintData256(const char* prefix, uint8_t* data, size_t size, const char* suffix)
{
	string strSHASum;
	ZSHA::SHA256(data, size, strSHASum);
	Print(prefix, strSHASum, suffix);
}
