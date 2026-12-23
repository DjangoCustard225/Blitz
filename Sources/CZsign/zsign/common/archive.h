#pragma once

#include "common.h"

struct ZipPlan;

class Zip
{
public:
	// Blitz: describes the signed IPA instead of writing it (see archive.cpp), so it can be
	// streamed. Files still exactly as they were unpacked from strSourceZip come from it
	// compressed, without being read or checked again; the rest are stored. status is 1 when
	// planned, -1 when only ArchiveReusing can do it (it needs zip64), 0 on error.
	static struct ZipPlan* Plan(const string& strFolder, const string& strSourceZip, int& status);
	static uint64_t PlanSize(const struct ZipPlan* plan);
	static int64_t PlanRead(const struct ZipPlan* plan, uint64_t offset, void* out, size_t length);
	static void PlanFree(struct ZipPlan* plan);
	// Blitz: writes that same zip to a file.
	static bool ArchiveReusing(const string& strFolder, const string& strZipFile, const string& strSourceZip);
	// Blitz: stamps a freshly unpacked file, so both know nothing has changed it since.
	static void MarkUnpacked(int fd);

private:
	static bool _WriteFileToZip(void* hZip, const string& strFile, const string& strRootFolder, int zip_level);
	static bool _CreateFolderToZip(void* hZip, const string& strFolder, const string& strRootFolder, int zip_level);
	static void GetModificationTime(const char* path, void* zi);
};
