import UIKit

// O-2 拆分：名字／签名输入＋提示＋失败留痕（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    @objc func signatureFieldChanged() {
        signatureEdited = true
        // 改动即清错误红边与提示（与名字行改动清提示同口径）。
        signatureFieldContainer?.isError = false
        if let wrap = signatureHintWrap, !wrap.isHidden { BearyMotion.setHidden(true, on: wrap) }
    }

    /// 改昵称输入：值回到上次失败记录值时复现失败提示；
    /// 不发预检请求（16 轻微11），重名由保存时服务端判定。
    @objc func nameFieldChanged() {
        namePrecheckWorkItem?.cancel()
        namePrecheckTask?.cancel()
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let accountId = currentAccountId,
           let record = BearyEditFailureStore.load(accountId: accountId),
           record.field == "name", record.value == name {
            showNameHint(message: profileErrorMessage(err: .server(record.code, nil)))
            return
        }
        hideNameHint()
        // 不再逐字预检（16 轻微11）：此前停 0.6s 就把候选昵称
        // 发 search 接口；保存时 PUT 是权威且会回重名错误，
        // 预检只是提前提示，不值得把每个候选名发出去。
    }

    func showNameHint(message: String) {
        nameHintLabel.text = message
        nameFieldContainer?.isError = true
        if let wrap = nameHintWrap { BearyMotion.setHidden(false, on: wrap) }
    }

    func hideNameHint() {
        nameFieldContainer?.isError = false
        if let wrap = nameHintWrap { BearyMotion.setHidden(true, on: wrap) }
    }

    func showSignatureHint(message: String) {
        signatureHintLabel.text = message
        signatureFieldContainer?.isError = true
        if let wrap = signatureHintWrap { BearyMotion.setHidden(false, on: wrap) }
    }

    /// 上次保存失败复现（数据同步审阅 #10）：记录里的值仍等于当前字段值
    /// 时，在字段旁内联复现原因；值已变（别处改过／已重填）则丢弃记录。
    /// 签名初值尚未拉到时不判：等 fetchInitialSignature 回来再复核，
    /// 不提前清记录。
    func restoreLastSaveFailureHint() {
        guard let accountId = currentAccountId,
              let record = BearyEditFailureStore.load(accountId: accountId) else { return }
        switch record.field {
        case "name":
            guard (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == record.value else {
                BearyEditFailureStore.clear(accountId: accountId)
                return
            }
            showNameHint(message: profileErrorMessage(err: .server(record.code, nil)))
        case "signature":
            guard initialSignature != nil else { return }
            guard (signatureField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == record.value else {
                BearyEditFailureStore.clear(accountId: accountId)
                return
            }
            showSignatureHint(message: profileErrorMessage(err: .server(record.code, nil)))
        default:
            BearyEditFailureStore.clear(accountId: accountId)
        }
    }

    /// 失败态持久化（数据同步审阅 #10）：只记有内联展示位的字段
    /// （名字／签名）的服务端码失败；用户名／头像失败无展示位，仍只走
    /// toast（现有行为），不记——不拿无位失败顶掉有位记录。
    func persistProfileSaveFailure(err: APIError, snapshot: SaveSnapshot) {
        guard case .server(let code, _) = err,
              let accountId = currentAccountId else { return }
        switch code {
        case "name_taken", "name_too_long", "name_no_text":
            BearyEditFailureStore.record(field: "name", code: code, value: snapshot.displayName, accountId: accountId)
        case "signature_too_long":
            BearyEditFailureStore.record(field: "signature", code: code, value: snapshot.signatureValue, accountId: accountId)
        default:
            break
        }
    }
}
