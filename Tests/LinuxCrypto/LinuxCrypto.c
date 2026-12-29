#include "LinuxCrypto.h"

int pp_gcm(int encrypt, const unsigned char *key, const unsigned char *nonce,
           const unsigned char *aad, int aad_size, const unsigned char *in, int size,
           unsigned char *out, unsigned char *tag) {
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return 0;
    int n = 0, final = 0;
    int ok = EVP_CipherInit_ex(ctx, EVP_aes_256_gcm(), NULL, key, nonce, encrypt) == 1
        && EVP_CipherUpdate(ctx, NULL, &n, aad, aad_size) == 1
        && EVP_CipherUpdate(ctx, out, &n, in, size) == 1
        && (encrypt || EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, tag) == 1)
        && EVP_CipherFinal_ex(ctx, out + n, &final) == 1
        && (!encrypt || EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag) == 1);
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}
