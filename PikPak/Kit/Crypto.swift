#if !arch(wasm32)
import Foundation
#if canImport(CryptoKit)
import CryptoKit
import CommonCrypto
#elseif os(Linux)
import LinuxCrypto
#endif

/// Protocol compatibility only. Legacy digests are required by the service for
/// the device identifier, content GCID and OSS request headers, never for keys.
enum Digest {
    static func md5(_ value: String) -> String {
        let data = Data(value.utf8)
        #if canImport(CryptoKit)
        return Data(Insecure.MD5.hash(data: data)).hex
        #else
        return digest(data, algorithm: EVP_md5()).hex
        #endif
    }

    static func sha1(_ data: Data) -> Data {
        #if canImport(CryptoKit)
        Data(Insecure.SHA1.hash(data: data))
        #else
        digest(data, algorithm: EVP_sha1())
        #endif
    }

    static func sha256(_ data: Data) -> Data {
        #if canImport(CryptoKit)
        Data(SHA256.hash(data: data))
        #else
        digest(data, algorithm: EVP_sha256())
        #endif
    }

    static func mac(_ data: Data, key: Data, legacy: Bool = false) -> Data {
        #if canImport(CryptoKit)
        let secret = SymmetricKey(data: key)
        if legacy { return Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: secret)) }
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: secret))
        #else
        let algorithm = legacy ? EVP_sha1() : EVP_sha256()
        var bytes = [UInt8](repeating: 0, count: 64)
        var written: UInt32 = 0
        _ = HMAC(algorithm, Array(key), Int32(key.count), Array(data), data.count, &bytes, &written)
        return Data(bytes.prefix(Int(written)))
        #endif
    }

    #if os(Linux)
    private static func digest(_ data: Data, algorithm: OpaquePointer?) -> Data {
        var buffer = [UInt8](repeating: 0, count: 64)
        var written: UInt32 = 0
        _ = EVP_Digest(Array(data), data.count, &buffer, &written, algorithm, nil)
        return Data(buffer.prefix(Int(written)))
    }
    #endif
}

enum BackupCrypto {
    static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func derive(password: String, salt: Data) throws -> Data {
        guard salt.count == 16, !password.isEmpty, password.utf8.count <= 4096 else { throw PikError.wrongPassword }
        var key = [UInt8](repeating: 0, count: 32)
        let rounds = 600_000
        #if canImport(CryptoKit)
        let result = password.withCString {
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), $0, password.utf8.count, Array(salt),
                                  salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, 32)
        }
        guard result == kCCSuccess else { throw PikError.wrongPassword }
        #else
        guard PKCS5_PBKDF2_HMAC(password, Int32(password.utf8.count), Array(salt), 16, Int32(rounds),
                                EVP_sha256(), 32, &key) == 1 else { throw PikError.wrongPassword }
        #endif
        return Data(key)
    }

    static func seal(_ data: Data, key: Data, purpose: String) throws -> Data {
        guard key.count == 32, data.count <= 64 * 1024 * 1024 else { throw PikError.invalidInput }
        let aad = Data(purpose.utf8)
        #if canImport(CryptoKit)
        let box = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: aad)
        guard let result = box.combined else { throw PikError.damaged }
        return result
        #else
        let nonce = random(12)
        var tag = [UInt8](repeating: 0, count: 16)
        var output = [UInt8](repeating: 0, count: data.count + 16)
        guard pp_gcm(1, Array(key), Array(nonce), Array(aad), Int32(aad.count), Array(data),
                     Int32(data.count), &output, &tag) == 1 else { throw PikError.damaged }
        return nonce + Data(output.prefix(data.count)) + Data(tag)
        #endif
    }

    static func open(_ data: Data, key: Data, purpose: String) throws -> Data {
        guard key.count == 32, (28...(64 * 1024 * 1024 + 28)).contains(data.count) else { throw PikError.wrongPassword }
        let aad = Data(purpose.utf8)
        #if canImport(CryptoKit)
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch { throw PikError.wrongPassword }
        #else
        let ciphertext = Array(data.dropFirst(12).dropLast(16))
        var tag = Array(data.suffix(16))
        var output = [UInt8](repeating: 0, count: ciphertext.count + 16)
        guard pp_gcm(0, Array(key), Array(data.prefix(12)), Array(aad), Int32(aad.count), ciphertext,
                     Int32(ciphertext.count), &output, &tag) == 1 else { throw PikError.wrongPassword }
        return Data(output.prefix(ciphertext.count))
        #endif
    }
}
#endif
