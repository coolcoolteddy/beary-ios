import UIKit
import CryptoKit

extension BearySyncSettingsViewController {
    var hasDAVPublication: Bool {
        guard let root = BearyPaths.appSupport else { return false }
        return DAVLocalDispatch.present(DAVPublicationCut.url(root))
    }

    func addDAVButton(to stack: UIStackView) {
        guard BearyWebDAV.trial || hasDAVPublication else { return }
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
        guard BearyWebDAV.dataAvailable, let account = BearyWebDAV.confirmedAccount() else {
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
        let alert = UIAlertController(title: NSLocalizedString("settings.sync.dav_action0", comment: ""), message: NSLocalizedString("settings.sync.dav_trial_note", comment: ""), preferredStyle: .alert)
        let cloudEnabled = BearyCloudKitSync.isEnabled
        if cloudEnabled {
            alert.message = (alert.message ?? "") + "\n\n" + NSLocalizedString("settings.sync.dav_cloud_network", comment: "")
        }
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
        if hasDAVPublication {
            alert.message = NSLocalizedString("settings.sync.dav_resume_note", comment: "")
            if BearyWebDAV.trial, !BearyWebDAV.running, let saved = try? BearyWebDAV.Config.read(account), saved.automaticAllowed {
                if cloudEnabled {
                    alert.message = (alert.message ?? "") + "\n\n" + NSLocalizedString("settings.sync.dav_auto_cloud", comment: "")
                }
                alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_auto_pause", comment: ""), style: .default) { [weak self] _ in
                    guard valid() else { return }
                    BearyWebDAV.changeAutomatic(saved, enabled: false) { message in
                        if valid() { self?.davMessage(message) }
                    }
                })
            }
            alert.addAction(UIAlertAction(title:NSLocalizedString("settings.sync.dav_resume", comment: ""),style:.default) { _ in
                guard valid() else { return }
                DAVLocalDispatch.intercept(.reauthorize,account:account)
            })
            alert.addAction(UIAlertAction(title:NSLocalizedString("settings.sync.dav_cancel", comment: ""),style:.cancel))
            present(alert,animated:true)
            return
        }
        guard BearyWebDAV.trial else { return }
        if BearyWebDAV.running {
            alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action4", comment: ""), style: .destructive) { _ in BearyWebDAV.cancel() })
        } else {
            do {
                if let saved = try BearyWebDAV.Config.read(account) {
                    if saved.publication == nil && (saved.storage == nil || (try? saved.readIdentity()) != saved.storage) {
                        alert.message = NSLocalizedString("settings.sync.dav_unbound", comment: "")
                        if cloudEnabled {
                            alert.message = (alert.message ?? "") + "\n\n" + NSLocalizedString("settings.sync.dav_action2", comment: "")
                        }
                        let preserveAction = UIAlertAction(title:NSLocalizedString("settings.sync.dav_preserve", comment: ""),style:.default) { [weak self] _ in
                            guard let self,valid(),!BearyCloudKitSync.isEnabled else { return }
                            DispatchQueue.global(qos:.userInitiated).async {
                                let result:String
                                do { try saved.preserveAndPause();result = NSLocalizedString("settings.sync.dav_preserved", comment: "") }
                                catch { result = NSLocalizedString("settings.sync.dav_reset_failed", comment: "") }
                                DispatchQueue.main.async { if valid() { self.davMessage(result) } }
                            }
                        }
                        preserveAction.isEnabled = !cloudEnabled
                        alert.addAction(preserveAction)
                    }
                    let booksAction = UIAlertAction(title:saved.includeStandaloneBooks == true ? NSLocalizedString("settings.sync.dav_stop_books", comment: "") : NSLocalizedString("settings.sync.dav_include_books", comment: ""),style:.default) { [weak self] _ in
                            guard let self,valid(),!BearyCloudKitSync.isEnabled,!BearyWebDAV.running,
                                  saved.canEditStandaloneBookEnrollment,
                                  let pin = BearyEntrySyncStore.RowSnapshot.capture() else { return }
                            let enable = saved.includeStandaloneBooks != true
                            let confirm = UIAlertController(title:enable ? NSLocalizedString("settings.sync.dav_confirm_books", comment: "") : NSLocalizedString("settings.sync.dav_confirm_stop_books", comment: ""),message:NSLocalizedString("settings.sync.dav_books_note", comment: ""),preferredStyle:.alert)
                            confirm.addAction(UIAlertAction(title:NSLocalizedString("settings.sync.dav_cancel", comment: ""),style:.cancel))
                            confirm.addAction(UIAlertAction(title:NSLocalizedString("settings.sync.dav_confirm", comment: ""),style:.default) { _ in
                                guard valid(),pin.current(),!BearyCloudKitSync.isEnabled,!BearyWebDAV.running,
                                      (try? BearyWebDAV.Config.read(account)) == saved else { return }
                                var c = saved;c.includeStandaloneBooks = enable
                                let grant = BearyWebDAV.Grant(c);defer { grant.revoke() }
                                do { try c.save(add:false,owner:BearyWebDAV.Owner(webDAV:grant),source:pin) }
                                catch { self.davMessage(NSLocalizedString("settings.sync.dav_save_failed", comment: "")) }
                            })
                            self.present(confirm,animated:true)
                    }
                    booksAction.isEnabled = !cloudEnabled && saved.canEditStandaloneBookEnrollment
                    alert.addAction(booksAction)
                    let existingAction = UIAlertAction(title:NSLocalizedString("settings.sync.dav_include_existing", comment: ""),style:.default) { [weak self] _ in
                        guard let self,valid(),!BearyCloudKitSync.isEnabled,!BearyWebDAV.running,
                              saved.canIncludeExistingEntries,
                              let pin = BearyEntrySyncStore.RowSnapshot.capture(),
                              let rows = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                              let proof = BearyEntrySync.diaryAdmission(accountId:account) else { return }
                        let ids = Set(rows.compactMap { row -> String? in
                            guard let id = row.id,BearyWebDAV.owns(row.authorId,account:account),row.isContentExposable,row.isLocked != true,
                                  !row.isDeviceOnly,row.quoteId == nil,row.quote == nil,proof.permits(.attachment,id),
                                  saved.excluded.contains(id) else { return nil }
                            return id
                        })
                        guard !ids.isEmpty else { self.davMessage(NSLocalizedString("settings.sync.dav_no_existing", comment: ""));return }
                        let confirm = UIAlertController(title:String(format: NSLocalizedString("settings.sync.dav_confirm_existing", comment: ""), Int64(ids.count)),message:NSLocalizedString("settings.sync.dav_existing_note", comment: ""),preferredStyle:.alert)
                        confirm.addAction(UIAlertAction(title:NSLocalizedString("settings.sync.dav_cancel", comment: ""),style:.cancel))
                        confirm.addAction(UIAlertAction(title:NSLocalizedString("settings.sync.dav_enroll", comment: ""),style:.default) { _ in
                            guard valid(),pin.current(),proof.current,!BearyCloudKitSync.isEnabled else { return }
                            var c = saved;c.enrolled = (c.enrolled ?? []).union(ids);c.excluded.subtract(ids)
                            let grant = BearyWebDAV.Grant(c);defer { grant.revoke() }
                            do { try c.save(add:false,owner:BearyWebDAV.Owner(webDAV:grant),source:pin) }
                            catch { self.davMessage(NSLocalizedString("settings.sync.dav_save_failed", comment: "")) }
                        })
                        self.present(confirm,animated:true)
                    }
                    existingAction.isEnabled = !cloudEnabled && saved.canIncludeExistingEntries
                    alert.addAction(existingAction)
                    let enabling = !saved.automaticAllowed
                    let title = enabling ? NSLocalizedString("settings.sync.dav_auto_enable", comment: "")
                        : NSLocalizedString("settings.sync.dav_auto_pause", comment: "")
                    let destination = saved.endpoint
                    let status = cloudEnabled && !enabling ? NSLocalizedString("settings.sync.dav_auto_cloud", comment: "")
                        : saved.automaticAllowed ? NSLocalizedString("settings.sync.dav_auto_on", comment: "")
                        : NSLocalizedString("settings.sync.dav_auto_off", comment: "")
                    alert.message = (alert.message ?? "") + "\n\n" + destination + "\n" + status
                    if enabling && !cloudEnabled && !BearyWebDAV.hasManualReceipt(saved) {
                        alert.message = (alert.message ?? "") + "\n" + NSLocalizedString("settings.sync.dav_auto_first", comment: "")
                    }
                    let toggle = UIAlertAction(title: title, style: .default) { [weak self] _ in
                        guard let self, valid(), !enabling || !BearyCloudKitSync.isEnabled else { return }
                        let apply = {
                            guard valid(), !enabling || !BearyCloudKitSync.isEnabled, !BearyWebDAV.running else {
                                self.davMessage(NSLocalizedString("settings.sync.dav_save_failed", comment: ""))
                                return
                            }
                            BearyWebDAV.changeAutomatic(saved, enabled: enabling) { [weak self] message in
                                if valid() { self?.davMessage(message) }
                            }
                        }
                        guard enabling else { apply(); return }
                        let note = NSLocalizedString("settings.sync.dav_auto_note", comment: "")
                        let prompt = UIAlertController(title: title, message: note + "\n\n" + destination, preferredStyle: .alert)
                        prompt.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_cancel", comment: ""), style: .cancel))
                        prompt.addAction(UIAlertAction(title: title, style: .default) { _ in apply() })
                        self.present(prompt, animated: true)
                    }
                    toggle.isEnabled = !enabling || (!cloudEnabled && saved.canStartAutomatic)
                    alert.addAction(toggle)
                    let syncAction = UIAlertAction(title: NSLocalizedString("settings.sync.dav_action5", comment: ""), style: .default) { [weak self] _ in
                        guard valid(), !BearyCloudKitSync.isEnabled else { return }
                        BearyWebDAV.syncManually(saved) { message in if valid() { self?.davMessage(message) } }
                    }
                    syncAction.isEnabled = !cloudEnabled
                    alert.addAction(syncAction)
                    let disconnectAction = UIAlertAction(title: NSLocalizedString("settings.sync.dav_disconnect", comment: ""), style: .destructive) { _ in
                        guard valid(), !BearyWebDAV.running, saved.canDisconnect else { return }
                        let confirm = UIAlertController(title: NSLocalizedString("settings.sync.dav_action0", comment: ""), message: NSLocalizedString("settings.sync.dav_forget", comment: ""), preferredStyle: .alert)
                        confirm.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action19", comment: ""), style: .cancel))
                        confirm.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_disconnect", comment: ""), style: .destructive) { _ in
                            guard valid(), !BearyWebDAV.running else { return }
                            BearyWebDAV.cancel()
                            do { try saved.disconnect() }
                            catch { self.davMessage(NSLocalizedString("settings.sync.dav_action8", comment: "")) }
                        })
                        self.present(confirm,animated: true)
                    }
                    disconnectAction.isEnabled = saved.canDisconnect
                    alert.addAction(disconnectAction)
                    alert.addTextField { $0.placeholder = NSLocalizedString("settings.sync.dav_action6", comment: ""); $0.isSecureTextEntry = true }
                    alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action7", comment: ""), style: .default) { [weak alert] _ in
                        guard let password = alert?.textFields?.first?.text, !password.isEmpty, valid(),
                              !BearyWebDAV.running,let pin = BearyEntrySyncStore.RowSnapshot.capture() else { return }
                        BearyWebDAV.cancel()
                        let grant = BearyWebDAV.Grant(saved)
                        let owner = BearyWebDAV.Owner(webDAV:grant)
                        DispatchQueue.global(qos:.userInitiated).async {
                            defer { grant.revoke() }
                            do {
                                let updated = try saved.replacingPassword(password,owner:owner,source:pin)
                                DispatchQueue.main.async {
                                    guard valid(),!BearyCloudKitSync.isEnabled else { return }
                                    BearyWebDAV.syncManually(updated) { message in if valid() { self.davMessage(message) } }
                                }
                            } catch {
                                DispatchQueue.main.async { if valid() { self.davMessage(NSLocalizedString("settings.sync.dav_action8", comment: "")) } }
                            }
                        }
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
                        let connectAction = UIAlertAction(title: create ? NSLocalizedString("settings.sync.dav_action12", comment: "") : NSLocalizedString("settings.sync.dav_action13", comment: ""), style: .default) { [weak alert] _ in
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
                        }
                        connectAction.isEnabled = !cloudEnabled
                        alert.addAction(connectAction)
                    }
                }
            } catch { davMessage(NSLocalizedString("settings.sync.dav_action20", comment: "")); return }
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("settings.sync.dav_action21", comment: ""), style: .cancel))
        present(alert, animated: true)
    }
}
