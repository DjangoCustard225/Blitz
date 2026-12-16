#pragma once
// Autosign: files unpacked only as hashes. The unpacker records resource files (anything
// zsign never reads, only hashes for CodeResources) here instead of writing them to disk.
// zsign's file helpers consult it: folder listings include them, hashing returns the stored
// hashes, deleting a folder or writing a real file over one drops the entry, and the packer
// copies them from the original IPA. Paths are full paths, as zsign builds them.
#include <string>
#include <vector>

namespace ZVirtual {
	void Clear();
	void Add(const std::string& path, const std::string& sha1, const std::string& sha256);
	bool Has(const std::string& path);
	bool Hashes(const std::string& path, std::string& sha1, std::string& sha256);
	void Remove(const std::string& path);
	void RemoveUnder(const std::string& folder);
	std::vector<std::string> NamesIn(const std::string& folder);
}
