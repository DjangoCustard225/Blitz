#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// What to unpack. Extensions can follow separately, once it is known whether to keep them.
enum { CZSIGN_EVERYTHING = 0, CZSIGN_WITHOUT_EXTENSIONS = 1, CZSIGN_ONLY_EXTENSIONS = 2 };

/// Unpack an IPA into an empty folder, or its extensions (CZSIGN_ONLY_EXTENSIONS) into the
/// folder the rest was unpacked to. Returns 0 on success.
int czsign_extract(const char *ipa, const char *folder, int part);

/// How long the last unpack spent on its biggest file; `wait` is what checking, hashing and
/// writing it added on top. Returns 1 if libcompression inflated it, 0 if zlib did.
int czsign_biggest_file_timing(double *read, double *inflate, double *wait);

/// How long the last unpack spent creating folders, then writing files.
void czsign_unpack_phases(double *folders, double *files);

/// Read Payload/<App>.app/<name> straight from the IPA. Returns its length and a malloc'd
/// buffer the caller must free(), or a negative number.
long czsign_read_app_file(const char *ipa, const char *name, void **out);

/// Sign the app unpacked from `ipa` into `folder`. With `plan`, the signed IPA is described
/// rather than written (*plan is set; read it with czsign_plan_read, and keep `folder` and
/// `ipa` until czsign_plan_free); if that is impossible, or without `plan`, it is written to
/// `output`. Files signing left alone come straight from `ipa`. Returns 0 on success and
/// reports how long signing and packing took.
///
/// `profiles` holds one profile per bundle: the app's first, then one for each extension when
/// `keep_extensions` is set (otherwise extensions are removed).
int czsign_sign(const char *ipa, const char *folder, const char *p12, const char *password,
                const char *const *profiles, int profile_count, int keep_extensions,
                const char *bundle_id, const char *output, void **plan,
                double *sign_seconds, double *pack_seconds);

/// The app extensions in an IPA, as newline-separated "PlugIns/Name.appex" paths relative to
/// the app (malloc'd into *out; free it). Returns how many, or -1 if the IPA can't be read.
int czsign_list_extensions(const char *ipa, char **out);

/// The size of a planned IPA, and reading `length` bytes of it at `offset` (returns the
/// count, 0 past the end, -1 on error; safe from several threads).
uint64_t czsign_plan_size(const void *plan);
int64_t czsign_plan_read(const void *plan, uint64_t offset, void *buffer, size_t length);
void czsign_plan_free(void *plan);


/// A fresh TLS identity for the local install server: `p12` holds the server's certificate and
/// key, `ca` the DER of the certificate to trust. All outputs are malloc'd.
int czsign_make_install_identity(const char *host, const char *password, unsigned char **p12,
                                 size_t *p12_size, unsigned char **ca, size_t *ca_size);

/// A new private key and certificate request, both PEM (malloc'd).
int czsign_make_csr(char **key_pem, char **csr_pem);

/// The signing .p12 (malloc'd) from the key and Apple's certificate; also returns the team ID.
int czsign_make_p12(const char *key_pem, const unsigned char *cert_der, size_t cert_size,
                    const char *password, unsigned char **p12, size_t *p12_size,
                    char *team, int team_size);

#ifdef __cplusplus
}
#endif
