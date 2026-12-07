import CryptoKit
import Foundation

/// SHA-256 十六进制拼法共享入口（可复用资源 26 遍第 4 条）：图片磁盘键、
/// 实况磁盘键、离线保存键与登录 nonce 四处原逐字相同，只收这一行拼法；
/// 各缓存的输入（URL／liveKey／离线键／nonce）与目录名、桶隔离口径全部保留。
enum BearyCrypto {
    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    /// 字符串版：登录 nonce 等以 String 入参的调用点走这里，不在调用点拼 Data。
    static func sha256Hex(_ string: String) -> String {
        return sha256Hex(Data(string.utf8))
    }
}
