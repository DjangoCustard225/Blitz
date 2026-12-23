#pragma once
#include "common.h"

typedef function<bool (bool bFolder, const string& strPath)> enum_folder_callback;

class ZFile
{
public:
	static bool		ReadFile(const char* szFile, string& strData);
	static bool		WriteFile(const char* szFile, const string& strData);
	static bool		WriteFile(const char* szFile, const char* szData, size_t sLen);
	static bool		WriteFileV(string& strData, const char* szPath, ...);
	static bool		AppendFile(const char* szFile, const string& strData);
	static bool		AppendFile(const char* szFile, const char* szData, size_t sLen);
	static bool		IsFolder(const char* szFolder);
	static bool		CreateFolder(const char* szFolder);
	static bool		CreateFolderV(const char* szPath, ...);
	static bool		RemoveFile(const char* szFile);
	static bool		RemoveFileV(const char* szPath, ...);
	static bool		RemoveFolder(const char* szFolder);
	static bool		IsFileExists(const char* szFile);
	static bool		IsFileExistsV(const char* szPath, ...);
	static bool		CopyFile(const char* szSrcFile, const char* szDestFile);
	static bool		CopyFileV(const char* szSrcFile, const char* szDestPath, ...);
	static string	GetFullPath(const char* szPath);
	static void*	MapFile(const char* path, size_t offset, size_t size, size_t* psize, bool ro);
	static bool		UnmapFile(void* base, size_t size);
	static bool		IsPathSuffix(const string& strPath, const char* suffix);
	static bool		EnumFolder(const char* szFolder, bool bRecursive, enum_folder_callback filter, enum_folder_callback callback);

private:
	static int RemoveFolderCallBack(const char* fpath, const struct stat* sb, int typeflag, struct FTW* ftwbuf);

private:
	static map<void*, void*> s_mapFiles;
};
