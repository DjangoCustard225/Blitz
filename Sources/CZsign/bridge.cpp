#include <chrono>
#include "CZsign.h"
#include "common.h"
#include "archive.h"
#include "bundle.h"
#include "log.h"
#include "openssl.h"
#include <list>

static double since(chrono::steady_clock::time_point start) {
    return chrono::duration<double>(chrono::steady_clock::now() - start).count();
}

extern "C" int czsign_sign(const char *ipa, const char *folder, const char *p12, const char *password,
                           const char *const *profiles, int profile_count, int keep_extensions,
                           const char *bundle_id, const char *output, void **plan,
                           double *sign_seconds, double *pack_seconds) {
    if (plan) *plan = nullptr;
    auto start = chrono::steady_clock::now();
    ZLog::SetLogLever(ZLog::E_NONE);
    // One profile per bundle (the app first, then any extensions kept); zsign gives each
    // bundle the profile whose application identifier ends with its bundle ID.
    // SHA-256 code directories only (the second flag), as Xcode makes for any recent iOS.
    list<ZSignAsset> assets;
    for (int i = 0; i < profile_count; i++) {
        assets.emplace_back();
        if (!assets.back().Init("", p12, profiles[i], "", password, false, true, false)) return -1;
    }
    if (assets.empty()) return -1;

    ZBundle bundle;
    bundle.m_bRemoveExtensions = !keep_extensions;
    vector<string> none;
    if (!bundle.SignFolder(&assets, folder, bundle_id, "", "", none, none, true, false, false, false)) return -2;

    size_t pos = bundle.m_strAppFolder.rfind("Payload");
    if (pos == string::npos || pos == 0) return -3;
    string base = bundle.m_strAppFolder.substr(0, pos - 1);
    if (sign_seconds) *sign_seconds = since(start);
    start = chrono::steady_clock::now();
    if (plan) {
        int status = 0;
        ZipPlan *made = Zip::Plan(base, ipa, status);
        if (made) {
            *plan = made;
            if (pack_seconds) *pack_seconds = since(start);
            return 0;
        }
        if (status == 0) return -4; // otherwise it needs the file packer
    }
    bool packed = Zip::ArchiveReusing(base, output, ipa);
    if (pack_seconds) *pack_seconds = since(start);
    return packed ? 0 : -4;
}

extern "C" uint64_t czsign_plan_size(const void *plan) {
    return Zip::PlanSize((const ZipPlan *)plan);
}

extern "C" int64_t czsign_plan_read(const void *plan, uint64_t offset, void *buffer, size_t length) {
    return Zip::PlanRead((const ZipPlan *)plan, offset, buffer, length);
}

extern "C" void czsign_plan_free(void *plan) {
    Zip::PlanFree((ZipPlan *)plan);
}
