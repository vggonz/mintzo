import Foundation
import OpenSSL

/// AES-GCM (128 or 256 bit keys) on OpenSSL, for the encrypted-message and encrypted-file formats of OMEMO.
public enum AESGCM {
    public static let tagLength = 16

    /// Encrypts `plaintext`; the authentication tag is returned apart from the ciphertext.
    public static func encrypt(iv: Data, key: Data, plaintext: Data) -> (ciphertext: Data, tag: Data)? {
        guard let cipher = cipher(forKeyLength: key.count), !iv.isEmpty, let context = EVP_CIPHER_CTX_new() else { return nil }
        defer { EVP_CIPHER_CTX_free(context) }

        guard EVP_EncryptInit_ex(context, cipher, nil, nil, nil) == 1,
              EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_IVLEN, Int32(iv.count), nil) == 1,
              key.withUnsafeBytes({ keyBytes in
                  iv.withUnsafeBytes { ivBytes in
                      EVP_EncryptInit_ex(
                          context, nil, nil,
                          keyBytes.bindMemory(to: UInt8.self).baseAddress,
                          ivBytes.bindMemory(to: UInt8.self).baseAddress)
                  }
              }) == 1
        else { return nil }

        var output = [UInt8](repeating: 0, count: plaintext.count + 16)
        var written: Int32 = 0
        var total = 0
        if !plaintext.isEmpty {
            let ok = plaintext.withUnsafeBytes { input in
                EVP_EncryptUpdate(context, &output, &written, input.bindMemory(to: UInt8.self).baseAddress, Int32(plaintext.count))
            }
            guard ok == 1 else { return nil }
            total = Int(written)
        }
        var finalWritten: Int32 = 0
        guard output.withUnsafeMutableBufferPointer({ buffer in
            EVP_EncryptFinal_ex(context, buffer.baseAddress.map { $0 + total }, &finalWritten)
        }) == 1 else { return nil }
        total += Int(finalWritten)

        var tag = [UInt8](repeating: 0, count: tagLength)
        guard EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_GET_TAG, Int32(tagLength), &tag) == 1 else { return nil }
        return (Data(output[0..<total]), Data(tag))
    }

    /// Decrypts and authenticates. Returns `nil` when the tag does not match. Without an explicit `tag`, the last
    /// 16 bytes of `ciphertext` are the tag.
    public static func decrypt(iv: Data, key: Data, ciphertext: Data, tag: Data? = nil) -> Data? {
        let body: Data
        let authTag: Data
        if let tag {
            body = ciphertext
            authTag = tag
        } else {
            guard ciphertext.count >= tagLength else { return nil }
            body = ciphertext.prefix(ciphertext.count - tagLength)
            authTag = ciphertext.suffix(tagLength)
        }
        guard authTag.count == tagLength, !iv.isEmpty,
              let cipher = cipher(forKeyLength: key.count), let context = EVP_CIPHER_CTX_new()
        else { return nil }
        defer { EVP_CIPHER_CTX_free(context) }

        guard EVP_DecryptInit_ex(context, cipher, nil, nil, nil) == 1,
              EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_IVLEN, Int32(iv.count), nil) == 1,
              key.withUnsafeBytes({ keyBytes in
                  iv.withUnsafeBytes { ivBytes in
                      EVP_DecryptInit_ex(
                          context, nil, nil,
                          keyBytes.bindMemory(to: UInt8.self).baseAddress,
                          ivBytes.bindMemory(to: UInt8.self).baseAddress)
                  }
              }) == 1
        else { return nil }

        var output = [UInt8](repeating: 0, count: body.count + 16)
        var written: Int32 = 0
        var total = 0
        if !body.isEmpty {
            let ok = body.withUnsafeBytes { input in
                EVP_DecryptUpdate(context, &output, &written, input.bindMemory(to: UInt8.self).baseAddress, Int32(body.count))
            }
            guard ok == 1 else { return nil }
            total = Int(written)
        }

        var tagBytes = [UInt8](authTag)
        guard EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_TAG, Int32(tagLength), &tagBytes) == 1 else { return nil }
        var finalWritten: Int32 = 0
        guard output.withUnsafeMutableBufferPointer({ buffer in
            EVP_DecryptFinal_ex(context, buffer.baseAddress.map { $0 + total }, &finalWritten)
        }) > 0 else { return nil }
        total += Int(finalWritten)
        return Data(output[0..<total])
    }

    private static func cipher(forKeyLength length: Int) -> OpaquePointer? {
        switch length {
        case 16: return EVP_aes_128_gcm()
        case 32: return EVP_aes_256_gcm()
        default: return nil
        }
    }
}
