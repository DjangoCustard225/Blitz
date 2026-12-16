// Keys and certificates made on the phone itself, so no private key ever ships with the app.
#include <cstdlib>
#include <cstring>
#include <string>
#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/rand.h>
#include <openssl/rsa.h>
#include <openssl/x509v3.h>
#include "CZsign.h"

namespace {

unsigned char *copy(const void *data, size_t size) {
    auto *out = (unsigned char *)malloc(size);
    if (out) memcpy(out, data, size);
    return out;
}

bool extension(X509 *cert, X509 *issuer, int nid, const std::string &value) {
    X509V3_CTX context;
    X509V3_set_ctx(&context, issuer, cert, nullptr, nullptr, 0);
    X509_EXTENSION *ext = X509V3_EXT_conf_nid(nullptr, &context, nid, value.c_str());
    if (!ext) return false;
    bool ok = X509_add_ext(cert, ext, -1) == 1;
    X509_EXTENSION_free(ext);
    return ok;
}

X509 *certificate(const std::string &name, EVP_PKEY *key, int days) {
    X509 *cert = X509_new();
    X509_set_version(cert, 2);
    BIGNUM *serial = BN_new();
    BN_rand(serial, 127, BN_RAND_TOP_ANY, BN_RAND_BOTTOM_ANY);
    BN_to_ASN1_INTEGER(serial, X509_get_serialNumber(cert));
    BN_free(serial);
    X509_gmtime_adj(X509_getm_notBefore(cert), -3600);
    X509_gmtime_adj(X509_getm_notAfter(cert), 60L * 60 * 24 * days);
    X509_NAME_add_entry_by_txt(X509_get_subject_name(cert), "CN", MBSTRING_UTF8,
                               (const unsigned char *)name.c_str(), -1, -1, 0);
    X509_set_pubkey(cert, key);
    return cert;
}

// 3DES and SHA-1 wrapping: what Apple's Security framework reads on every iOS version.
bool pack(EVP_PKEY *key, X509 *cert, const char *password, unsigned char **out, size_t *size) {
    int pbe = NID_pbe_WithSHA1And3_Key_TripleDES_CBC;
    PKCS12 *p12 = PKCS12_create(password, "Blitz", key, cert, nullptr, pbe, pbe, 2048, -1, 0);
    if (!p12 || PKCS12_set_mac(p12, password, -1, nullptr, 0, 2048, EVP_sha1()) != 1) {
        PKCS12_free(p12);
        return false;
    }
    unsigned char *der = nullptr;
    int length = i2d_PKCS12(p12, &der);
    PKCS12_free(p12);
    if (length <= 0) return false;
    *out = copy(der, length);
    *size = length;
    OPENSSL_free(der);
    return *out != nullptr;
}

}  // namespace

extern "C" int czsign_make_install_identity(const char *host, const char *password,
                                            unsigned char **p12, size_t *p12_size,
                                            unsigned char **ca, size_t *ca_size) {
    EVP_PKEY *ca_key = EVP_RSA_gen(2048), *key = EVP_RSA_gen(2048);
    if (!ca_key || !key) return -1;
    unsigned char tag[3];
    RAND_bytes(tag, sizeof(tag));
    char name[48];
    snprintf(name, sizeof(name), "Blitz Install CA %02X%02X%02X", tag[0], tag[1], tag[2]);

    X509 *root = certificate(name, ca_key, 3650);
    X509_set_issuer_name(root, X509_get_subject_name(root));
    bool ok = extension(root, root, NID_basic_constraints, "critical,CA:TRUE,pathlen:0")
        && extension(root, root, NID_key_usage, "critical,keyCertSign")
        && extension(root, root, NID_subject_key_identifier, "hash")
        && X509_sign(root, ca_key, EVP_sha256()) > 0;

    // iOS rejects server certificates valid for more than 825 days.
    X509 *leaf = certificate(host, key, 820);
    X509_set_issuer_name(leaf, X509_get_subject_name(root));
    ok = ok && extension(leaf, root, NID_basic_constraints, "critical,CA:FALSE")
        && extension(leaf, root, NID_key_usage, "critical,digitalSignature,keyEncipherment")
        && extension(leaf, root, NID_ext_key_usage, "serverAuth")
        && extension(leaf, root, NID_subject_alt_name, std::string("DNS:") + host)
        && X509_sign(leaf, ca_key, EVP_sha256()) > 0;

    // The CA's private key is freed here and never stored: nothing else can ever be issued
    // under the certificate the user is asked to trust.
    EVP_PKEY_free(ca_key);

    ok = ok && pack(key, leaf, password, p12, p12_size);
    if (ok) {
        unsigned char *der = nullptr;
        int length = i2d_X509(root, &der);
        ok = length > 0 && (*ca = copy(der, length)) != nullptr;
        if (ok) *ca_size = length;
        OPENSSL_free(der);
    }
    X509_free(root);
    X509_free(leaf);
    EVP_PKEY_free(key);
    return ok ? 0 : -1;
}

extern "C" int czsign_make_csr(char **key_pem, char **csr_pem) {
    EVP_PKEY *key = EVP_RSA_gen(2048);
    X509_REQ *request = X509_REQ_new();
    BIO *key_out = BIO_new(BIO_s_mem()), *csr_out = BIO_new(BIO_s_mem());
    X509_NAME_add_entry_by_txt(X509_REQ_get_subject_name(request), "CN", MBSTRING_ASC,
                               (const unsigned char *)"Blitz", -1, -1, 0);
    bool ok = key && X509_REQ_set_pubkey(request, key) == 1 && X509_REQ_sign(request, key, EVP_sha256()) > 0
        && PEM_write_bio_PrivateKey(key_out, key, nullptr, nullptr, 0, nullptr, nullptr) == 1
        && PEM_write_bio_X509_REQ(csr_out, request) == 1;
    if (ok) {
        char *data = nullptr;
        long length = BIO_get_mem_data(key_out, &data);
        *key_pem = strndup(data, length);
        length = BIO_get_mem_data(csr_out, &data);
        *csr_pem = strndup(data, length);
    }
    BIO_free(key_out);
    BIO_free(csr_out);
    X509_REQ_free(request);
    EVP_PKEY_free(key);
    return ok ? 0 : -1;
}

extern "C" int czsign_make_p12(const char *key_pem, const unsigned char *cert_der, size_t cert_size,
                               const char *password, unsigned char **p12, size_t *p12_size,
                               char *team, int team_size) {
    BIO *in = BIO_new_mem_buf(key_pem, -1);
    EVP_PKEY *key = PEM_read_bio_PrivateKey(in, nullptr, nullptr, nullptr);
    BIO_free(in);
    const unsigned char *cursor = cert_der;
    X509 *cert = d2i_X509(nullptr, &cursor, (long)cert_size);
    // Apple puts the team ID in the certificate's organisational unit.
    bool ok = key && cert && X509_check_private_key(cert, key) == 1
        && X509_NAME_get_text_by_NID(X509_get_subject_name(cert), NID_organizationalUnitName, team, team_size) > 0
        && pack(key, cert, password, p12, p12_size);
    EVP_PKEY_free(key);
    X509_free(cert);
    return ok ? 0 : -1;
}
