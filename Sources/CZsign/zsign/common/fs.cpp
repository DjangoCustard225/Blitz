#include "fs.h"
#include "vfs.h"
#include <set>

#if !defined(S_ISREG) && defined(S_IFMT) && defined(S_IFREG)
#define S_ISREG(m) (((m)&S_IFMT) == S_IFREG)
#endif

map<void*, void*> ZFile::s_mapFiles;

void* ZFile::MapFile(const char* path, size_t offset, size_t size, size_t* psize, bool ro)
{
	void* base = NULL;

	int fd = open(path, ro ? O_RDONLY : O_RDWR);
	if (fd >= 0) {
		if (size <= 0) {
			struct stat st = { 0 };
			fstat(fd, &st);
			size = st.st_size;
		}

		if (NULL != psize) {
			*psize = size;
		}

		base = mmap(NULL, size, ro ? PROT_READ : PROT_READ | PROT_WRITE, MAP_SHARED, fd, offset);
		if (MAP_FAILED == base) {
			base = NULL;
		} else if (!ro) {
			futimens(fd, NULL); // Blitz: mark it changed for Zip::ArchiveReusing
		}
		close(fd);
	}

	return base;
}

bool ZFile::UnmapFile(void* base, size_t size)
{
	return (0 == munmap(base, size));
}

bool ZFile::WriteFile(const char* szFile, const char* szData, size_t sLen)
{
	if (NULL == szFile) {
		return false;
	}

	ZVirtual::Remove(szFile); // a real file now
	FILE* fp = NULL;
	_fopen64(fp, szFile, "wb");
	if (NULL != fp) {
		size_t written = 0;
		size_t to_write = sLen;
		if (NULL != szData) {
			while (written < to_write) {
				size_t ret = fwrite(szData + written, 1, to_write - written, fp);
				if (ret <= 0) {
					break;
				}
				written += ret;
			}
		}
		fclose(fp);
		return (written == to_write);
	} else {
		ZLog::ErrorV("WriteFile: Failed in fopen! %s, %s\n", szFile, strerror(errno));
	}
	return false;
}

bool ZFile::WriteFile(const char* szFile, const string& strData)
{
	return WriteFile(szFile, strData.data(), strData.size());
}

bool ZFile::WriteFileV(string& strData, const char* szPath, ...)
{
	FORMAT_V(szPath, szRealPath);
	return WriteFile(szRealPath, strData);
}

bool ZFile::ReadFile(const char* szFile, string& strData)
{
	strData.clear();
	FILE* fp = NULL;
	_fopen64(fp, szFile, "rb");
	if (NULL != fp) {
		_fseeki64(fp, 0, SEEK_END);
		int64_t to_read = _ftelli64(fp);
		_fseeki64(fp, 0, SEEK_SET);
		to_read = (to_read > 0 ? to_read : 0);
		strData.resize((size_t)to_read);
		if (strData.capacity() >= (size_t)to_read) {
			int64_t readed = 0;
			while (readed < to_read) {
				size_t ret = fread(&(strData[(size_t)readed]), 1, (size_t)(to_read - readed), fp);
				if (ret <= 0) {
					break;
				}
				readed += ret;
			}
		}
		fclose(fp);
		return (strData.size() == to_read);
	}
	return false;
}

bool ZFile::AppendFile(const char* szFile, const char* szData, size_t sLen)
{
	ZVirtual::Remove(szFile); // a real file now
	FILE* fp = NULL;
	_fopen64(fp, szFile, "ab+");
	if (NULL != fp) {
		int64_t towrite = sLen;
		while (towrite > 0) {
			int64_t nwrite = fwrite(szData + (sLen - towrite), 1, towrite, fp);
			if (nwrite <= 0) {
				break;
			}
			towrite -= nwrite;
		}

		fclose(fp);
		return (towrite > 0) ? false : true;
	} else {
		ZLog::ErrorV("AppendFile: Failed in fopen! %s, %s\n", szFile, strerror(errno));
	}
	return false;
}

bool ZFile::AppendFile(const char* szFile, const string& strData)
{
	return AppendFile(szFile, strData.data(), strData.size());
}

bool ZFile::IsFolder(const char* szFolder)
{
	struct stat st = { 0 };
	return 0 == stat(szFolder, &st) && S_ISDIR(st.st_mode);
}

bool ZFile::CreateFolder(const char* szFolder)
{
	string strPath = GetFullPath(szFolder);
	if (!IsFolder(strPath.c_str())) {
		size_t pos = 0;
		pos = strPath.find('/', pos);
		while (string::npos != pos) {
			string strFolder = strPath.substr(0, pos++);
			if (!strFolder.empty()) {
				if (0 != mkdir(strFolder.c_str(), 0755)) {
					if (EEXIST != errno) {
						return false;
					}
				}
			}
			pos = strPath.find('/', pos);
		}
		if (0 != mkdir(strPath.c_str(), 0755)) {
			if (EEXIST != errno) {
				return false;
			}
		}
		return true;
	}
	return true;
}

bool ZFile::CreateFolderV(const char* szPath, ...)
{
	FORMAT_V(szPath, szFolder);
	return CreateFolder(szFolder);
}

int ZFile::RemoveFolderCallBack(const char* fpath, const struct stat* sb, int typeflag, struct FTW* ftwbuf)
{
	int ret = remove(fpath);
	if (ret) {
		perror(fpath);
	}
	return ret;
}

bool ZFile::RemoveFolder(const char* szFolder)
{
	ZVirtual::RemoveUnder(szFolder);
	if (!IsFolder(szFolder)) {
		RemoveFile(szFolder);
		return true;
	}
	return nftw(szFolder, RemoveFolderCallBack, 64, FTW_DEPTH | FTW_PHYS);
}

bool ZFile::RemoveFile(const char* szFile)
{
	if (ZVirtual::Has(szFile)) {
		ZVirtual::Remove(szFile);
		return true;
	}
	return (0 == remove(szFile));
}

bool ZFile::RemoveFileV(const char* szPath, ...)
{
	FORMAT_V(szPath, szFile);
	return RemoveFile(szFile);
}

bool ZFile::IsFileExists(const char* szFile)
{
	if (NULL == szFile) {
		return false;
	}

	return (0 == access(szFile, F_OK));
}

bool ZFile::IsFileExistsV(const char* szPath, ...)
{
	FORMAT_V(szPath, szFile);
	return IsFileExists(szFile);
}

bool ZFile::CopyFile(const char* szSrcFile, const char* szDestFile)
{

	int src_id = -1;
	int dest_fd = -1;
	ssize_t sum_readed = 0;
	ssize_t sum_written = 0;
	ZVirtual::Remove(szDestFile); // a real file now
	src_id = open(szSrcFile, O_RDONLY);
	if (-1 != src_id) {
		dest_fd = open(szDestFile, O_CREAT | O_WRONLY | O_TRUNC, 0644);
		if (-1 != dest_fd) {
			char buffer[65536];
			ssize_t bytes_read = read(src_id, buffer, sizeof(buffer));
			while (bytes_read > 0) {
				sum_readed += bytes_read;
				ssize_t bytes_written = write(dest_fd, buffer, bytes_read);
				if (bytes_written != bytes_read) {
					break;
				}
				sum_written += bytes_written;
				bytes_read = read(src_id, buffer, sizeof(buffer));
			}
			close(dest_fd);
		}
		close(src_id);
	}

	if (-1 == src_id || -1 == dest_fd || sum_readed != sum_written) {
		return false;
	}

	return true;

}

bool ZFile::CopyFileV(const char* szSrcFile, const char* szDestPath, ...)
{
	FORMAT_V(szDestPath, szDestFile);
	return CopyFile(szSrcFile, szDestFile);
}

string ZFile::GetFullPath(const char* szPath)
{
	string strPath = szPath;
	if (!strPath.empty()) {
		char path[PATH_MAX] = { 0 };
		if (NULL != realpath(szPath, path)) {
			strPath = path;
		}
		ZUtil::StringReplace(strPath, "//", "/");
	}
	return strPath;
}

bool ZFile::IsPathSuffix(const string& strPath, const char* suffix)
{
	size_t nPos = strPath.rfind(suffix);
	if (string::npos != nPos) {
		if (nPos == (strPath.size() - strlen(suffix))) {
			return true;
		}
	}
	return false;
}

bool ZFile::EnumFolder(const char* szFolder, bool bRecursive, enum_folder_callback filter, enum_folder_callback callback)
{
	string strFolder = szFolder;
	if (strFolder.empty() || NULL == callback) {
		return false;
	}

	DIR* dir = opendir(szFolder);
	if (NULL == dir) {
		return false;
	}
	
	std::set<string> setSeen; // Blitz: real names, so a virtual file never shows up twice
	bool bStopped = false;
	dirent* ptr = readdir(dir);
	while (NULL != ptr) {
		if (0 == strcmp(ptr->d_name, ".") || 0 == strcmp(ptr->d_name, "..")) {
			ptr = readdir(dir);
			continue;
		}
		setSeen.insert(ptr->d_name);

		string strPath = strFolder + "/" + ptr->d_name;

		bool bFolder = false;
		if (DT_DIR == ptr->d_type) {
			bFolder = true;
		} else if (DT_UNKNOWN == ptr->d_type) {
			struct stat st = { 0 };
			if (0 == stat(strPath.c_str(), &st) && S_ISDIR(st.st_mode)) {
				bFolder = true;
			}
		}

		if (NULL != filter) {
			if (filter(bFolder, strPath)) {
				ptr = readdir(dir);
				continue;
			}
		}

		if (callback(bFolder, strPath)) {
			bStopped = true;
			break;
		}

		if (bFolder && bRecursive) {
			EnumFolder(strPath.c_str(), bRecursive, filter, callback);
		}

		ptr = readdir(dir);
	}
	closedir(dir);

	// Blitz: then the files unpacked only as hashes (see vfs.h).
	if (!bStopped) {
		for (const string& strName : ZVirtual::NamesIn(strFolder)) {
			if (setSeen.count(strName)) {
				continue;
			}
			string strPath = strFolder + "/" + strName;
			if (NULL != filter && filter(false, strPath)) {
				continue;
			}
			if (callback(false, strPath)) {
				break;
			}
		}
	}

	return true;
}

