import UIKit

// O-2 拆分：UITextFieldDelegate（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

// MARK: - UITextFieldDelegate（U3：名字 Return 切到 handle，handle Return 收键盘）

extension BearyEditProfileViewController: UITextFieldDelegate {
    func textFieldDidBeginEditing(_ textField: UITextField) {
        // 生日选择器先指到当前值（ID 卡表单同款）；名字/签名/用户名行不处理。
        if textField === birthdayField {
            syncBirthdayPickerDate()
        }
    }

    /// F13：网页 maxlength 口径——打字即截断（名字 30、签名 60、用户名 20；输入法
    /// 组字中不截断，组字结束后的超长部分在下一次输入时截断）。
    /// 计数单位与服务端一致：服务端用 JS `.length`（UTF-16 码元）判上限，
    /// 故这里也按 `utf16.count` 计；截断按字素簇累加，绝不拆开一个表情或
    /// 代理对（旧口径按 `String.count` 字素簇计，30 个生僻表情在客户端能
    /// 通过、服务端算 60 码元会拒）。
    private func truncatedToUTF16Limit(_ value: String, limit: Int) -> String {
        var result = ""
        var total = 0
        for ch in value {
            let w = ch.utf16.count
            if total + w > limit { break }
            total += w
            result.append(ch)
        }
        return result
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        // 生日行只读（只走选择器）：禁键盘输入与粘贴，避免文本与生日状态脱节。
        if textField === birthdayField { return false }
        if textField.markedTextRange != nil { return true }
        let maxLength: Int
        if textField === nameField {
            maxLength = 30
        } else if textField === signatureField {
            maxLength = 60
        } else if textField === handleField {
            maxLength = 20
        } else {
            return true
        }
        let current = textField.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        let proposed = current.replacingCharacters(in: swiftRange, with: string)
        if proposed.utf16.count > maxLength {
            textField.text = truncatedToUTF16Limit(proposed, limit: maxLength)
            // 审计-个人页设置：超长粘贴截断时 toast 提示（单字键入到顶不提示，
            // 免得每敲一字都弹；多字替换视为粘贴才提示；光标落末尾是
            // 程序赋值固有行为，本条只补提示，不改光标逻辑）。
            if string.count > 1 {
                BearyToast.show(in: view, message: NSLocalizedString("profile.paste_truncated", comment: ""))
            }
            return false
        }
        return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === nameField {
            signatureField.becomeFirstResponder()
        } else if textField === signatureField {
            handleField.becomeFirstResponder()
        } else if textField === handleField {
            textField.resignFirstResponder()
        }
        return true
    }
}

// MARK: - 上次保存失败（数据同步审阅 #10）

/// 上次保存失败：{字段，服务端码，提交值}，落盘一份（最新一次为准）；
/// 回到编辑页时值仍对得上即在字段旁内联复现原因；保存成功即清。
/// DM 待发文件同款：Application Support 下按账号分文件，JSON 编解码、原子写。
enum BearyEditFailureStore {
    struct Record: Codable {
        var field: String
        var code: String
        var value: String
        var accountId: Int
        var atMs: Int
    }

    private static let fileName = "beary_edit_failure"

    static func record(field: String, code: String, value: String, accountId: Int) {
        let record = Record(field: field, code: code, value: value, accountId: accountId, atMs: Int(Date().timeIntervalSince1970 * 1000))
        guard let url = fileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load(accountId: Int) -> Record? {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    static func clear(accountId: Int) {
        guard let url = fileURL(accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func fileURL(accountId: Int) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("\(fileName)_\(accountId).json")
    }
}
