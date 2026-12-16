#include "vfs.h"
#include <map>
#include <mutex>
#include <set>
#include <shared_mutex>
#include <unordered_map>

namespace {
struct Hash {
	std::string sha1, sha256;
};
std::shared_mutex g_lock;
std::unordered_map<std::string, Hash> g_files;
std::map<std::string, std::set<std::string>> g_folders; // folder -> file names, ordered for RemoveUnder

void Split(const std::string& path, std::string& folder, std::string& name) {
	size_t slash = path.rfind('/');
	folder = slash == std::string::npos ? "" : path.substr(0, slash);
	name = slash == std::string::npos ? path : path.substr(slash + 1);
}

std::string Trimmed(const std::string& folder) {
	std::string f = folder;
	while (f.size() > 1 && f.back() == '/') f.pop_back();
	return f;
}
} // namespace

namespace ZVirtual {

void Clear() {
	std::unique_lock<std::shared_mutex> lock(g_lock);
	g_files.clear();
	g_folders.clear();
}

void Add(const std::string& path, const std::string& sha1, const std::string& sha256) {
	std::string folder, name;
	Split(path, folder, name);
	std::unique_lock<std::shared_mutex> lock(g_lock);
	g_files[path] = Hash{sha1, sha256};
	g_folders[folder].insert(name);
}

bool Has(const std::string& path) {
	std::shared_lock<std::shared_mutex> lock(g_lock);
	return !g_files.empty() && g_files.count(path) > 0;
}

bool Hashes(const std::string& path, std::string& sha1, std::string& sha256) {
	std::shared_lock<std::shared_mutex> lock(g_lock);
	auto it = g_files.find(path);
	if (it == g_files.end()) return false;
	sha1 = it->second.sha1;
	sha256 = it->second.sha256;
	return true;
}

void Remove(const std::string& path) {
	std::string folder, name;
	Split(path, folder, name);
	std::unique_lock<std::shared_mutex> lock(g_lock);
	if (g_files.erase(path)) {
		auto it = g_folders.find(folder);
		if (it != g_folders.end()) {
			it->second.erase(name);
			if (it->second.empty()) g_folders.erase(it);
		}
	}
}

void RemoveUnder(const std::string& folder) {
	std::string root = Trimmed(folder);
	std::string prefix = root + "/";
	std::unique_lock<std::shared_mutex> lock(g_lock);
	auto drop = [&](std::map<std::string, std::set<std::string>>::iterator it) {
		for (const std::string& name : it->second) g_files.erase(it->first + "/" + name);
		return g_folders.erase(it);
	};
	auto self = g_folders.find(root);
	if (self != g_folders.end()) drop(self);
	// Everything under root/ sorts together (siblings like "root.bak" sort before "root/").
	for (auto it = g_folders.lower_bound(prefix); it != g_folders.end() && it->first.compare(0, prefix.size(), prefix) == 0;) {
		it = drop(it);
	}
}

std::vector<std::string> NamesIn(const std::string& folder) {
	std::shared_lock<std::shared_mutex> lock(g_lock);
	auto it = g_folders.find(Trimmed(folder));
	if (it == g_folders.end()) return {};
	return std::vector<std::string>(it->second.begin(), it->second.end());
}

} // namespace ZVirtual
