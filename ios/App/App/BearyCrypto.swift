import CryptoKit
import Foundation

/// SHA-256 十六进制拼法共享入口（可复用资源 26 遍第 4 条）：图片磁盘键、
/// 实况磁盘键与登录 nonce 三处原逐字相同，只收这一行拼法；
/// 各缓存的输入（URL／liveKey／nonce）与目录名、桶隔离口径全部保留。
enum BearyCrypto {
    /// 字节 → 小写 hex、无分隔符：Data／字节数组切片／摘要等
    /// Sequence<UInt8> 共用这一行拼法；大写或带 # 的颜色 hex 不走这里。
    static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ data: Data) -> String {
        return hex(SHA256.hash(data: data))
    }
    /// 字符串版：登录 nonce 等以 String 入参的调用点走这里，不在调用点拼 Data。
    static func sha256Hex(_ string: String) -> String {
        return sha256Hex(Data(string.utf8))
    }
}
