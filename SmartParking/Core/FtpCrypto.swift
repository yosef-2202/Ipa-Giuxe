import Foundation
import CryptoKit

/// Mã hóa / giải mã AES-256-GCM đồng bộ byte-for-byte với PC (Python), SV (Python) và APK (Android).
/// Định dạng: "SPENC1" (6 byte) + Nonce (12 byte) + Ciphertext || GCM Tag (16 byte).
enum FtpCrypto {
    private static let magic = Data("SPENC1".utf8)
    private static let key: SymmetricKey = {
        let digest = SHA256.hash(data: Data("TBGROUP_SMARTPARKING_FTP_E2EE_2026_KEY_V1".utf8))
        return SymmetricKey(data: digest)
    }()

    static func hasMagic(_ data: Data) -> Bool {
        data.count >= magic.count && data.prefix(magic.count) == magic
    }

    static func encryptForFtp(_ plain: Data) -> Data {
        guard !plain.isEmpty, !hasMagic(plain) else { return plain }
        do {
            let nonce = AES.GCM.Nonce()
            let sealed = try AES.GCM.seal(plain, using: key, nonce: nonce)
            var out = Data()
            out.reserveCapacity(magic.count + 12 + sealed.ciphertext.count + 16)
            out.append(magic)
            out.append(contentsOf: nonce)
            out.append(sealed.ciphertext)
            out.append(sealed.tag)
            return out
        } catch {
            return plain
        }
    }

    static func decryptFromFtp(_ blob: Data) -> Data {
        guard !blob.isEmpty, hasMagic(blob), blob.count > 34 else { return blob }
        do {
            let nonceData = blob.subdata(in: 6..<18)
            let ctLen = blob.count - 18 - 16
            guard ctLen >= 0 else { return blob }
            let ct = blob.subdata(in: 18..<(18 + ctLen))
            let tag = blob.subdata(in: (18 + ctLen)..<blob.count)
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
            return try AES.GCM.open(box, using: key)
        } catch {
            return blob
        }
    }
}
