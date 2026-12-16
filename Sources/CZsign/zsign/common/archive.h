#pragma once

#include "common.h"

struct ZipPlan;

class Zip
{
public:
	
	static bool Archive(const string& strFolder, const string& strZipFile, int nZipLevel);
	// Autosign: like Archive (stored), but files still exactly as they were unpacked from
	// strSourceZip are copied from it compressed, without being read or checked again.
	static bool ArchiveReusing(const string& strFolder, const string& strZipFile, const string& strSourceZip);
	// Stamp a freshly unpacked file, so ArchiveReusing knows nothing has changed it since.
	static void MarkUnpacked(int fd);
	// Autosign: the zip ArchiveReusing would write, described instead (see archive.cpp), so it
	// can be streamed. status is 1 when planned, -1 when only ArchiveReusing can do it, 0 on error.
	static struct ZipPlan* Plan(const string& strFolder, const string& strSourceZip, int& status);
	static uint64_t PlanSize(const struct ZipPlan* plan);
	static int64_t PlanRead(const struct ZipPlan* plan, uint64_t offset, void* out, size_t length);
	static void PlanFree(struct ZipPlan* plan);
	static bool Extract(const char* zip_file, const char* output_folder);

private:
	typedef function<bool(void* hFile, bool bFolder, const string& strPath)> enum_zip_items_callback;

private:
	static bool _EnumZipItems(const char* zip_file, enum_zip_items_callback callback);
	static bool _ReadFileFromZip(void* hZip, const string& strPath, const string& strRootFolder);
	static bool _Extract(const char* zip_file, const char* output_folder);
	static bool _WriteFileToZip(void* hZip, const string& strFile, const string& strRootFolder, int zip_level);
	static bool _CreateFolderToZip(void* hZip, const string& strFolder, const string& strRootFolder, int zip_level);
	static void GetModificationTime(const char* path, void* zi);
};
