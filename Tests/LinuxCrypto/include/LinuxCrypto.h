// Test host adapter only. Apple builds use CryptoKit and CommonCrypto.
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <openssl/md5.h>

int pp_gcm(int encrypt, const unsigned char *key, const unsigned char *nonce,
           const unsigned char *aad, int aad_size, const unsigned char *in, int size,
           unsigned char *out, unsigned char *tag);
