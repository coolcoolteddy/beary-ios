import UIKit
import CryptoKit

extension BearySyncSettingsViewController {
    func addDAVButton(to stack: UIStackView) {
        guard BearyWebDAV.trial else { return }
        let button = UIButton(type: .system)
        button.setTitle(NSLocalizedString("settings.sync.dav_action0", comment: ""), for: .normal)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        button.addTarget(self, action: #selector(openDAV), for: .touchUpInside)
        stack.addArrangedSubview(button)
    }

    private func davMessage(_ text: String) {
        guard viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: NSLocalizedString("settings.sync.dav_action0", comment: ""), message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action1", comment: ""), style: .default))
        present(alert, animated: true)
    }

    @objc private func openDAV() {
        guard let account = BearyWebDAV.confirmedAccount() else {
            davMessage(NSLocalizedString("settings.sync.dav_action2", comment: "")); return
        }
        let session = SessionManager.shared.currentSessionGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let revision = SessionManager.shared.mcpSessionRevision
        let valid = {
            SessionManager.shared.currentSessionGeneration == session &&
            SessionManager.shared.currentAuthEpoch == auth &&
            SessionManager.shared.confirmsCleanupOwner(account, revision: revision, scope: .transport)
        }
        let alert = UIAlertController(title: NSLocalizedString("settings.sync.dav_action0", comment: ""), message: "试验功能。默认只纳入新增普通日记和相关原件、附件、收藏与日记本。暂停后可纳入已有日记。永久删除会传播，旧副本可能保留。", preferredStyle: .alert)
        if let last = BearyWebDAV.lastStatus(account), let text = alert.message {
            alert.message = text + "\n\n" + last
        }
        func start(_ c: BearyWebDAV.Config, _ add: Bool) {
            guard valid() else { return }
            guard !BearyCloudKitSync.isEnabled else { self.davMessage(NSLocalizedString("settings.sync.dav_action2", comment: "")); return }
            BearyWebDAV.run(c, add: add) { [weak self] message in
                if valid() { self?.davMessage(message) }
            }
        }
        if let root = BearyPaths.appSupport,DAVLocalDispatch.present(DAVPublicationCut.url(root)) {
            alert.message = "本机有未完成的恢复。请使用原账号确认。恢复仅处理本机文件，不连接服务器。"
            alert.addAction(UIAlertAction(title:"确认并继续本机恢复",style:.default) { _ in
                guard valid() else { return }
                DAVLocalDispatch.intercept(.reauthorize,account:account)
            })
            alert.addAction(UIAlertAction(title:"取消",style:.cancel))
            present(alert,animated:true)
            return
        }
        if BearyWebDAV.running {
            alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action4", comment: ""), style: .destructive) { _ in BearyWebDAV.cancel() })
        } else {
            do {
                if let saved = try BearyWebDAV.Config.read(account) {
                    if saved.publication == nil && (saved.storage == nil || (try? saved.readIdentity()) != saved.storage) {
                        alert.message = "无法确认旧记录归属。请保留原件并重新确认同步位置。"
                        alert.addAction(UIAlertAction(title:"保留原件并暂停",style:.default) { [weak self] _ in
                            guard let self,valid(),!BearyCloudKitSync.isEnabled else { return }
                            DispatchQueue.global(qos:.userInitiated).async {
                                let result:String
                                do { try saved.preserveAndPause();result = "旧记录已保留，同步已暂停。" }
                                catch { result = "无法安全重置，原记录已保留。" }
                                DispatchQueue.main.async { if valid() { self.davMessage(result) } }
                            }
                        })
                    }
                    if saved.automatic != true && saved.installTip == nil && saved.roundJournal == nil {
                        alert.addAction(UIAlertAction(title:saved.includeStandaloneBooks == true ? "停止纳入独立日记本" : "纳入独立日记本",style:.default) { [weak self] _ in
                            guard let self,valid(),!BearyCloudKitSync.isEnabled,!BearyWebDAV.running,
                                  let pin = BearyEntrySyncStore.RowSnapshot.capture() else { return }
                            let enable = saved.includeStandaloneBooks != true
                            let confirm = UIAlertController(title:enable ? "同步独立日记本？" : "停止同步独立日记本？",message:"包括名称、封面和删除记录。不会因此纳入私密日记。停止后保留旧副本。",preferredStyle:.alert)
                            confirm.addAction(UIAlertAction(title:"取消",style:.cancel))
                            confirm.addAction(UIAlertAction(title:"确认",style:.default) { _ in
                                guard valid(),pin.current(),!BearyCloudKitSync.isEnabled else { return }
                                var c = saved;c.includeStandaloneBooks = enable
                                let grant = BearyWebDAV.Grant(c);defer { grant.revoke() }
                                do { try c.save(add:false,owner:BearyWebDAV.Owner(webDAV:grant),source:pin) }
                                catch { self.davMessage("未能保存，请重新选择") }
                            })
                            self.present(confirm,animated:true)
                        })
                    }
                    alert.addAction(UIAlertAction(title:"纳入已有普通日记",style:.default) { [weak self] _ in
                        guard let self,valid(),!BearyCloudKitSync.isEnabled,!BearyWebDAV.running,
                              saved.automatic != true,saved.roundJournal == nil,saved.installTip == nil,
                              let pin = BearyEntrySyncStore.RowSnapshot.capture(),
                              let rows = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                              let proof = BearyEntrySync.diaryAdmission(accountId:account) else { return }
                        let ids = Set(rows.compactMap { row -> String? in
                            guard let id = row.id,BearyWebDAV.owns(row.authorId,account:account),row.isContentExposable,row.isLocked != true,
                                  !row.isDeviceOnly,row.quoteId == nil,row.quote == nil,proof.permits(.attachment,id),
                                  saved.excluded.contains(id) else { return nil }
                            return id
                        })
                        guard !ids.isEmpty else { self.davMessage("没有符合条件的已有日记");return }
                        let confirm = UIAlertController(title:"纳入这 \(ids.count) 篇已有日记？",message:"开启后会同步正文、原件、附件、收藏和相关日记本。上锁、暗格和只留本机的内容除外。旧副本仍可能保留。",preferredStyle:.alert)
                        confirm.addAction(UIAlertAction(title:"取消",style:.cancel))
                        confirm.addAction(UIAlertAction(title:"纳入同步",style:.default) { _ in
                            guard valid(),pin.current(),proof.current,!BearyCloudKitSync.isEnabled else { return }
                            var c = saved;c.enrolled = (c.enrolled ?? []).union(ids);c.excluded.subtract(ids)
                            let grant = BearyWebDAV.Grant(c);defer { grant.revoke() }
                            do { try c.save(add:false,owner:BearyWebDAV.Owner(webDAV:grant),source:pin) }
                            catch { self.davMessage("未能保存，请重新选择") }
                        })
                        self.present(confirm,animated:true)
                    })
                    alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action5", comment: ""), style: .default) { [weak self] _ in
                        guard valid(), !BearyCloudKitSync.isEnabled else { return }
                        BearyWebDAV.syncManually(saved) { message in if valid() { self?.davMessage(message) } }
                    })
                    alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_disconnect", comment: ""), style: .destructive) { _ in
                        guard valid(), !BearyWebDAV.running else { return }
                        let confirm = UIAlertController(title: NSLocalizedString("settings.sync.dav_action0", comment: ""), message: NSLocalizedString("settings.sync.dav_forget", comment: ""), preferredStyle: .alert)
                        confirm.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action19", comment: ""), style: .cancel))
                        confirm.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_disconnect", comment: ""), style: .destructive) { _ in
                            guard valid(), !BearyWebDAV.running else { return }
                            BearyWebDAV.cancel()
                            do { try saved.disconnect() }
                            catch { self.davMessage(NSLocalizedString("settings.sync.dav_action8", comment: "")) }
                        })
                        self.present(confirm,animated: true)
                    })
                    alert.addTextField { $0.placeholder = NSLocalizedString("settings.sync.dav_action6", comment: ""); $0.isSecureTextEntry = true }
                    alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action7", comment: ""), style: .default) { [weak alert] _ in
                        guard let password = alert?.textFields?.first?.text, !password.isEmpty, valid(),
                              !BearyWebDAV.running else { return }
                        var updated = saved
                        updated.password = password
                        do {
                            guard try BearyWebDAV.Config.read(account) == saved else { return }
                            try updated.save(add: false)
                            start(updated,false)
                        } catch { self.davMessage(NSLocalizedString("settings.sync.dav_action8", comment: "")) }
                    })
                } else {
                    for (index, label) in ["https://nas.example/dav/",NSLocalizedString("settings.sync.dav_action9", comment: ""),NSLocalizedString("settings.sync.dav_action10", comment: ""),NSLocalizedString("settings.sync.dav_action11", comment: "")].enumerated() { // local-first: allow settings placeholder only
                        alert.addTextField {
                            $0.placeholder = label
                            $0.isSecureTextEntry = index >= 2
                            $0.autocapitalizationType = .none
                            $0.autocorrectionType = .no
                            $0.spellCheckingType = .no
                        }
                    }
                    for create in [true,false] {
                        alert.addAction(UIAlertAction(title: create ? NSLocalizedString("settings.sync.dav_action12", comment: "") : NSLocalizedString("settings.sync.dav_action13", comment: ""), style: .default) { [weak alert] _ in
                            guard valid(), let values = alert?.textFields?.map({ $0.text ?? "" }),
                                  values.count == 4, (try? BearyDAVWire.directory(values[0])) != nil,
                                  !values[1].contains(":"), !values[1].isEmpty, !values[2].isEmpty,
                                  !create || values[3].isEmpty else { self.davMessage(NSLocalizedString("settings.sync.dav_action14", comment: "")); return }
                            let key = create ? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } : Data(base64Encoded: values[3])
                            guard let key, key.count == 32 else { self.davMessage(NSLocalizedString("settings.sync.dav_action15", comment: "")); return }
                            let config = BearyWebDAV.Config(account: account, endpoint: values[0], user: values[1], password: values[2], key: key, create: create)
                            if !create { start(config,true); return }
                            let prompt = UIAlertController(title: NSLocalizedString("settings.sync.dav_action16", comment: ""), message: NSLocalizedString("settings.sync.dav_action17", comment: "") + key.base64EncodedString(), preferredStyle: .alert)
                            prompt.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action18", comment: ""), style: .default) { _ in start(config,true) })
                            prompt.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action19", comment: ""), style: .cancel))
                            self.present(prompt, animated: true)
                        })
                    }
                }
            } catch { davMessage(NSLocalizedString("settings.sync.dav_action20", comment: "")); return }
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action21", comment: ""), style: .cancel))
        present(alert, animated: true)
    }
}
