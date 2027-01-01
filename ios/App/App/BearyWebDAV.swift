import Foundation
import CryptoKit
import Security
import UIKit
import Darwin


// Darwin open-time nonblocking advisory locks. Never unlink a lock file:
// a second inode would invalidate exclusion while the first fd is alive.
final class DAVProcessLease {
    private let descriptor:Int32
    init(_ root:URL,_ name:String) throws {
        guard root.isFileURL,["round","commit"].contains(name) else { throw BearyDAVWire.Failure.invalid }
        let url = root.appendingPathComponent(".beary-dav-"+name+".lock")
        let fd = Darwin.open(url.path,O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC,mode_t(0o600))
        guard fd >= 0 else { throw BearyDAVWire.Failure.retry }
        var info = stat()
        guard Darwin.fstat(fd,&info) == 0,info.st_mode & S_IFMT == S_IFREG,info.st_nlink == 1 else {
            Darwin.close(fd);throw BearyDAVWire.Failure.invalid
        }
        descriptor = fd
    }
    deinit { Darwin.close(descriptor) }
}

// Plaintext staging requires complete file protection before the first byte.
// Foundation may bridge the attribute as FileProtectionType or its NSString
// raw value. Unknown or missing readback never authorizes the application.
enum DAVPlaintextProtection {
    static func isComplete(_ raw:Any?) -> Bool {
        let name = (raw as? FileProtectionType)?.rawValue ?? (raw as? String)
        return name == FileProtectionType.complete.rawValue
    }

    #if DEBUG && BEARY_HOSTLESS_RECEIPTS && targetEnvironment(simulator)
    // This conditional is compiled only into the no-app CoreTests target.
    // Its simulator may implement both protection APIs without exposing the
    // attribute. Independent same-volume controls demonstrate that limitation;
    // a present but wrong protection value is never an unobservable result.
    static func simulatorUnobservable(_ subject:Any?,written:Any?,assigned:Any?) -> Bool {
        subject == nil && written == nil && assigned == nil
    }
    private static func verifiedSimulatorLimitation(_ url:URL,observed:Any?,manager:FileManager) throws -> Bool {
        let fixture = manager.temporaryDirectory.standardizedFileURL
        let subject = url.standardizedFileURL
        let stage = subject.deletingLastPathComponent()
        let sandbox = stage.deletingLastPathComponent()
        let prefix = ".dav-stage-"
        let file = subject.lastPathComponent
        let namePrefix = file.hasPrefix(".part-") ? ".part-" : ".row-"
        guard observed == nil,sandbox.deletingLastPathComponent().path == fixture.path,
              UUID(uuidString:sandbox.lastPathComponent) != nil,
              stage.lastPathComponent.hasPrefix(prefix),UUID(uuidString:String(stage.lastPathComponent.dropFirst(prefix.count))) != nil,
              file.hasPrefix(namePrefix),UUID(uuidString:String(file.dropFirst(namePrefix.count))) != nil else { return false }
        let control = fixture.appendingPathComponent("dav-protection-control-"+UUID().uuidString)
        try Data([0]).write(to:control,options:[.withoutOverwriting,.completeFileProtection])
        defer { try? manager.removeItem(at:control) }
        var a = stat(),b = stat()
        guard Darwin.lstat(subject.path,&a) == 0,Darwin.lstat(control.path,&b) == 0,
              a.st_mode & S_IFMT == S_IFREG,b.st_mode & S_IFMT == S_IFREG,
              a.st_dev == b.st_dev,a.st_ino != b.st_ino else { return false }
        let written = try manager.attributesOfItem(atPath:control.path)[.protectionKey]
        try manager.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:control.path)
        let assigned = try manager.attributesOfItem(atPath:control.path)[.protectionKey]
        guard simulatorUnobservable(observed,written:written,assigned:assigned) else { return false }
        print("DAV disposable simulator: complete-protection APIs succeeded; all three independent attribute readings unavailable. Device protection remains unverified.")
        return true
    }
    #endif

    static func requireComplete(at url:URL) throws {
        let manager = FileManager.default
        try manager.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
        let observed = try manager.attributesOfItem(atPath:url.path)[.protectionKey]
        if isComplete(observed) { return }
        #if DEBUG && BEARY_HOSTLESS_RECEIPTS && targetEnvironment(simulator)
        if try verifiedSimulatorLimitation(url,observed:observed,manager:manager) { return }
        #endif
        throw DAVGeneration.Fault.forbidden
    }
}

enum BearyWebDAV {
    typealias F = BearyDAVWire.Failure
    static func hash(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    struct Config: Codable, Equatable {
        let account: Int
        let endpoint: String
        let user: String
        var password: String
        var key: Data
        var create: Bool
        var automatic: Bool?
        // Credential changes are a single Keychain operation. Only the random
        // generation is compared here. A password change never rewrites a sync tip.
        var credentialGeneration: UUID? = nil
        struct Consent: Codable, Equatable {
            let id: UUID
            let storage: DAVStorageIdentity
            let generation: UUID?
        }
        var consent: Consent? = nil
        var automaticAllowed: Bool {
            guard automatic == true, let consent, consent.storage == storage,
                  consent.storage.route == route, consent.storage.account == account,
                  consent.generation == credentialGeneration else { return false }
            return true
        }
        var canStartAutomatic: Bool {
            canDisconnect && !create && !needsRecoveryChoice && davPending == nil &&
            davInstall == nil && storage != nil && BearyWebDAV.hasManualReceipt(self)
        }

        func setAutomatic(_ enabled: Bool, grant: Grant) throws {
            let lease = try DAVProcessLease(Self.url(account).deletingLastPathComponent(), "round")
            defer { withExtendedLifetime(lease) {} }
            let owner = Owner(webDAV: grant)
            guard (enabled ? owner.current() : (automaticAllowed && grant.localOwnerValid && owner.original.current())),
                  grant.account == account, grant.target == target,
                  try Self.read(account) == self, clearPlan == nil,
                  let pin = BearyEntrySyncStore.RowSnapshot.capture() else { throw F.stale }
            var next = self
            next.automatic = enabled
            next.consent = nil
            if enabled {
                guard canStartAutomatic, let storage else { throw F.stale }
                func current() -> Bool {
                    owner.current() && pin.current() && !BearyPaths.restoreAdmission.blocked &&
                    (try? readIdentity()) == storage && (try? Self.read(account)) == self
                }
                BearyDAVWire.forgetWriteProof()
                try BearyDAVWire.verifyWrites(self, owner, pin: pin, current: current)
                guard current() else { throw F.stale }
                next.consent = Consent(id: UUID(), storage: storage, generation: credentialGeneration)
            }
            try next.save(add: false, owner: owner, source: pin)
        }
        struct RowIntent:Codable,Equatable {
            let route:UUID; let parent:String; let id:String; let desired:String; let revision:String
        }
        var enrolled:Set<String>? = nil
        var roundJournal:DAVGeneration.RoundJournal? = nil
        var roundBase:[String:String]? = nil
        var roundTip:String? = nil
        struct InstallPlan:Codable,Equatable {
            let account:Int
            let route:UUID
            let clear:Int
            let tip:String
            let before:DAVGeneration.Inventory
            let image:[String:String]
            let retaining:Set<String>
            let after:[String:String]
            let documents:[String:[BearyDiaryAttachment]]
            let attachmentDeletes:[BearyAttachmentSyncRecord]
            var receipts:[String:Data] = [:]
            var restoreHandles:[String:BearyTombstoneStore.DAVDelete]? = nil
            var localBookScope:DAVGeneration.BookScope? = nil
            func message(_ p:BearyPurgeSyncRecord) throws -> Data {
                let id = p.entryId
                return try DAVGeneration.encode(["dav16-terminal",String(account),route.uuidString,String(clear),tip,
                    id,String(p.purgedAt),p.deviceId,image["entry/"+id] ?? "absent",image["trash/"+id] ?? "absent",
                    BearyWebDAV.hash(try DAVGeneration.encode(documents[id] ?? []))])
            }
            func signingKey(_ secret:Data) throws -> Curve25519.Signing.PrivateKey {
                let key = HKDF<SHA256>.deriveKey(inputKeyMaterial:SymmetricKey(data:secret),salt:Data(route.uuidString.utf8),
                    info:Data("Beary.DAV.local.terminal.signature.v1".utf8),outputByteCount:32)
                return try Curve25519.Signing.PrivateKey(rawRepresentation:key.withUnsafeBytes { Data($0) })
            }
            func verified(_ p:BearyPurgeSyncRecord,key:Data) -> Bool {
                guard let signature = receipts[p.entryId],let message = try? message(p),let signer = try? signingKey(key) else { return false }
                return signer.publicKey.isValidSignature(signature,for:message)
            }
        }
        var davInstall:InstallPlan? = nil
        var pendingDeletes:[String:BearyTombstoneStore.DAVDelete]? = nil
        var includeStandaloneBooks:Bool? = nil
        var roundLocalBooks:Set<String>? = nil
        var roundAssociatedBooks:Set<String>? = nil
        var installTip:String? = nil
        var installClear:Int? = nil
        struct Stage:Codable,Equatable {
            let operation:UUID
            let binding:String
            let hashes:[String]
        }
        var staged:Stage? = nil
        var singleMedia:String? = nil
        var retiringJournals:[String:String]? = nil
        var clearPlan:DAVClearPlan? = nil
        var storage:DAVStorageIdentity? = nil
        var publication:DAVPublicationCut? = nil
        var localTarget:DAVGeneration.Inventory? = nil
        var installBinding:String? = nil
        var needsRecoveryChoice:Bool {
            storage == nil && (roundJournal != nil || davInstall != nil || installTip != nil || transaction != nil || davPending != nil)
        }
        func readIdentity(create:Bool = false) throws -> DAVStorageIdentity {
            try DAVStorageIdentity.identity(Self.url(account).deletingLastPathComponent(),account:account,route:route,
                destination:BearyWebDAV.hash(try DAVGeneration.encode([target,user,UserDefaults.standard.string(forKey:DAVStorageIdentity.revocationKey) ?? "initial"])),create:create)
        }
        var incomingIDs:Set<String>? = nil
        var readTip:String? = nil
        var readClear:Int? = nil
        var readCursor:Int? = nil
        var readPages:[String:Data]? = nil
        var davPending:RowIntent? = nil
        var davBase:[String:String]? = nil
        var start = Date.nowMs
        var excluded: Set<String> = []
        var applied: Receipt? = nil
        var receipt: String?
        var intent: String?
        var route = UUID()
        var sequence: UUID? = nil
        var cleanup: Set<String>? = nil
        var originalScope: String? = nil
        struct Credentials: Codable {
            let user: String
            let password: String
            let key: Data
            var generation: UUID? = nil
        }
        struct Transaction: Codable, Equatable {
            let version: Int
            let owner: String
            let tip: String
            let expected: [String:String]
            let rows: [Note]
            var installed: Set<String>
            var binding: String? = nil
            var parent: String? = nil
            var tag: String? = nil
            var objects: [String:Data] = [:]
            var sealedHead: Data? = nil
            var sent: Set<String> = []
            var inputs: [String:String] = [:]
            func validate(_ scope: String?, _ target: String) throws {
                guard version == 2, owner == scope, binding == target,
                      installed.isSubset(of:Set(rows.map { $0.id })),sent.isSubset(of:Set(objects.keys)),
                      objects.allSatisfy({ BearyWebDAV.hash($0.value) == $0.key }) else { throw F.stale }
            }
        }
        var transaction: Transaction? = nil
        static let journalLock = NSLock()
        static func url(_ account: Int) throws -> URL {
            guard let root = BearyPaths.appSupport else { throw F.partial }
            return root.appendingPathComponent("dav-journal-v1-" + String(account))
        }
        // Never adopt legacy remote state. A user may preserve the ciphertext
        // and return to an unlinked configuration after strict local checks.
        func preserveAndPause() throws {
            guard staged == nil,clearPlan == nil,publication == nil,!BearyPaths.restoreAdmission.blocked,
                  !BearyLocalClearDurableState.hasUnresolved,BearyWebDAV.dataAvailable,
                  let admission = BearyTombstonePropagation.CleanupAdmission.capture(account,scope:.transport),
                  let pin = BearyEntrySyncStore.RowSnapshot.capture(),let live = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                  let bin = BearyTrashSyncStore.completeExportItems(accountId:account),
                  let table = BearyTombstoneStore.strictBackupVoiceTombstones(accountId:account),
                  Set(live.compactMap(\.id)).isDisjoint(with:bin.map(\.id)),
                  live.allSatisfy({ table[$0.id ?? ""] != .purge }),pin.current() else { throw F.conflict }
            let source = try Self.url(account),root = source.deletingLastPathComponent()
            let lease = try DAVProcessLease(root,"round");defer { withExtendedLifetime(lease) {} }
            guard try !DAVStageOwner.pending(root),admission.valid(account),try Self.read(account) == self else { throw F.stale }
            let archive = root.appendingPathComponent("dav-legacy-"+UUID().uuidString)
            let bytes = try Data(contentsOf:source) // local-first: allow existing encrypted local journal
            try bytes.write(to:archive,options:[.withoutOverwriting,.completeFileProtection])
            guard DAVRestoreJournal.syncFile(archive),try Data(contentsOf:archive) == bytes,admission.valid(account),pin.current() else { throw F.partial } // local-first: allow local archive readback
            var keyItem = Self.query(account)
            keyItem[kSecAttrAccount as String] = archive.lastPathComponent
            keyItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            keyItem[kSecValueData as String] = key
            guard SecItemAdd(keyItem as CFDictionary,nil) == errSecSuccess else { throw F.denied }
            var check = Self.query(account);check[kSecAttrAccount as String] = archive.lastPathComponent
            check[kSecReturnData as String] = true
            var stored:CFTypeRef?
            guard SecItemCopyMatching(check as CFDictionary,&stored) == errSecSuccess,stored as? Data == key else { throw F.denied }
            var reset = Self(account:account,endpoint:endpoint,user:user,password:password,key:key,create:false)
            reset.sequence = sequence;reset.automatic = false;reset.credentialGeneration = credentialGeneration
            reset.excluded = Set(live.compactMap(\.id)).union(bin.map(\.id)).union(table.keys)
            reset.storage = try reset.readIdentity(create:true)
            let grant = Grant(self);defer { grant.revoke() }
            guard pin.current(),admission.valid(account) else { throw F.stale }
            try reset.save(add:false,owner:Owner(webDAV:grant),source:pin)
        }
        // A cheap snapshot check for the settings menu; the durable operation
        // still acquires both process leases and verifies the current journal.
        var canIncludeExistingEntries: Bool {
            automatic != true && roundJournal == nil && installTip == nil
        }
        var canEditStandaloneBookEnrollment: Bool {
            canIncludeExistingEntries && davInstall == nil && publication == nil && staged == nil
        }
        var canDisconnect: Bool {
            staged == nil && clearPlan == nil && publication == nil && transaction == nil
                && roundJournal == nil && installTip == nil && cleanup?.isEmpty != false
        }
        func disconnect() throws {
            let root = try Self.url(account).deletingLastPathComponent()
            let round = try DAVProcessLease(root,"round");defer { withExtendedLifetime(round) {} }
            guard try !DAVStageOwner.pending(root) else { throw F.conflict }
            let lease = try DAVProcessLease(root,"commit")
            defer { withExtendedLifetime(lease) {} }
            Self.journalLock.lock(); defer { Self.journalLock.unlock() }
            guard canDisconnect, try Self.read(account) == self else { throw F.conflict }
            let journal = try Self.url(account)
            try FileManager.default.removeItem(at:journal)
            guard SecItemDelete(Self.query(account) as CFDictionary) == errSecSuccess else { throw F.denied }
        }
        var target: String { hash(Data("DAV9|\(account)|\(endpoint)|\(hash(key))".utf8)) }
        func seal<T: Encodable>(_ object: T, _ kind: String) throws -> Data {
            let data = try JSONEncoder().encode(object)
            guard key.count == 32, data.count < BearyDAVWire.maxBytes - 32,
                  let box = try AES.GCM.seal(data, using: SymmetricKey(data: key),
                    authenticating: Data((target + kind).utf8)).combined else { throw F.limit }
            return box
        }
        func open<T: Decodable>(_ data: Data, _ kind: String) throws -> T {
            guard key.count == 32 else { throw F.invalid }
            let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data),
                using: SymmetricKey(data: key), authenticating: Data((target + kind).utf8))
            return try JSONDecoder().decode(T.self, from: bytes)
        }
        static func query(_ account: Int) -> [String: Any] {
            [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"Beary.DAV11.private",
             kSecAttrAccount as String:String(account), kSecAttrSynchronizable as String:false]
        }
        static func read(_ account: Int) throws -> Config? {
            var q = query(account)
            q[kSecReturnData as String] = true
            var item: CFTypeRef?
            let s = SecItemCopyMatching(q as CFDictionary, &item)
            if s == errSecItemNotFound { return nil }
            guard s == errSecSuccess, let data = item as? Data else { throw F.denied }
            let secret = try JSONDecoder().decode(Credentials.self,from:data)
            guard secret.key.count == 32 else { throw F.invalid }
            let sealed = try Data(contentsOf:url(account)) // local-first: allow local protected journal only
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined:sealed),using:SymmetricKey(data:secret.key),authenticating: Data("journal-v1-\(account)".utf8))
            var result = try JSONDecoder().decode(Config.self,from:plain)
            guard result.account == account, result.user == secret.user, (result.transaction?.version ?? 2) == 2 else { throw F.invalid }
            result.credentialGeneration = secret.generation
            if result.automatic == true && !result.automaticAllowed {
                result.automatic = false
                result.consent = nil
            }
            result.password = secret.password
            result.key = secret.key
            return result
        }
        // Password changes are one Keychain-only commit. The encrypted journal
        // contains neither password nor a credential version. Do not pair a
        // Keychain update with a fallible disk rename. The round lease excludes
        // active transfers; the shared short owner/publication gate admits the
        // one atomic Keychain operation (no network or UI on this worker).
        func replacingPassword(_ replacement:String,owner:Owner,source:BearyEntrySyncStore.RowSnapshot) throws -> Config {
            guard !replacement.isEmpty,owner.grant.account == account,owner.grant.target == target,
                  owner.current(),source.current() else { throw F.stale }
            let root = try Self.url(account).deletingLastPathComponent()
            let round = try DAVProcessLease(root,"round");defer { withExtendedLifetime(round) {} }
            Self.journalLock.lock();defer { Self.journalLock.unlock() }
            let commit = try DAVProcessLease(root,"commit");defer { withExtendedLifetime(commit) {} }
            guard try Self.read(account) == self,clearPlan == nil,!BearyLocalClearDurableState.hasUnresolved,
                  owner.current(),source.current() else { throw F.stale }
            var next = self;next.password = replacement
            if replacement == password { return next }
            next.credentialGeneration = UUID()
            if next.automatic == true {
                next.automatic = false
                next.consent = nil
            }
            let secret = try JSONEncoder().encode(Credentials(user:user,password:replacement,key:key,
                generation: next.credentialGeneration))
            let query = Self.query(account) as CFDictionary
            let changes = [kSecValueData as String:secret] as CFDictionary
            try Self.commitPasswordChange(current:{owner.current() && source.current()},commit:{
                owner.commit(source,install:{ SecItemUpdate(query,changes) == errSecSuccess })
            },verify:{ try Self.read(account) == next })
            return next
        }
        // Actual password path uses this ordering. A false commit mutates
        // nothing; a successful single Keychain commit is never followed by a
        // disk write or a stale rollback. A revoked caller receives no grant.
        static func commitPasswordChange(current:() -> Bool,commit:() -> Bool,verify:() throws -> Bool) throws {
            guard current() else { throw F.stale }
            guard commit() else { throw F.denied }
            guard current(),try verify() else { throw F.partial }
        }
        mutating func save(add: Bool, owner: Owner? = nil, source: BearyEntrySyncStore.RowSnapshot? = nil, clearAuthorization:(() -> Bool)? = nil) throws {
            Self.journalLock.lock(); defer { Self.journalLock.unlock() }
            let url = try Self.url(account)
            let lease = try DAVProcessLease(url.deletingLastPathComponent(),"commit")
            defer { withExtendedLifetime(lease) {} }
            let prior = try Self.read(account)
            guard add ? prior == nil : prior?.sequence == sequence && prior?.target == target else { throw F.stale }
            if let clearAuthorization {
                guard !add,clearAuthorization(),BearyLocalClearDurableState.explicitClearDrained else { throw F.stale }
            } else {
                guard let owner,let source,owner.grant.account == account,owner.grant.target == target,
                      source.current(),prior?.clearPlan == nil,
                      !BearyLocalClearDurableState.hasUnresolved else { throw F.stale }
                if !owner.current() {
                    // iCloud can block network grants, but not revocation of this
                    // exact local consent. Retain the owner, pin and commit fences.
                    guard !add, BearyCloudKitSync.isEnabled, owner.grant.localOwnerValid, owner.original.current(),
                          var paused = prior, paused.automaticAllowed else { throw F.stale }
                    paused.automatic = false
                    paused.consent = nil
                    guard self == paused else { throw F.stale }
                }
            }
            guard add || (prior?.password == password && prior?.credentialGeneration == credentialGeneration) else { throw F.stale }
            var createdSecret = false
            defer { if createdSecret { SecItemDelete(Self.query(account) as CFDictionary) } }
            if add {
                let secret = try JSONEncoder().encode(Credentials(user:user,password:password,key:key))
                var q = Self.query(account)
                q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                q[kSecValueData as String] = secret
                guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw F.denied }
                createdSecret = true
            }
            sequence = UUID()
            var payload = self
            payload.key = Data()
            payload.password = ""
            payload.credentialGeneration = nil
            let bytes = try journalBytes(payload,key:key)
            let temp = url.deletingLastPathComponent().appendingPathComponent(".dav-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:temp) }
            try bytes.write(to:temp,options:[.withoutOverwriting,.completeFileProtection])
            let handle = try FileHandle(forWritingTo:temp)
            try handle.synchronize(); try handle.close()
            func install() -> Bool { (clearAuthorization?() ?? true) && Darwin.rename(temp.path,url.path) == 0 }
            let ok: Bool
            if let owner, let source { ok = owner.commit(source,install:install) }
            else { ok = install() }
            if ok { createdSecret = false }
            guard ok else { throw F.stale }
            let fd = Darwin.open(url.deletingLastPathComponent().path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw F.partial }
            defer { Darwin.close(fd) }
            guard Darwin.fsync(fd) == 0, try Self.read(account) == self else { throw F.partial }
        }
        func decodeJournal(_ bytes: Data) throws -> Config {
            let clear = try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:SymmetricKey(data:key),authenticating:Data("journal-v1-\(account)".utf8))
            return try JSONDecoder().decode(Config.self,from:clear)
        }
        func journalBytes(_ payload: Config,key: Data) throws -> Data {
            guard let bytes = try AES.GCM.seal(JSONEncoder().encode(payload),using:SymmetricKey(data:key),authenticating:Data("journal-v1-\(account)".utf8)).combined else { throw F.invalid }
            return bytes
        }
    }
    // DAV explicitly configured local authority. The sentinel is storage identity,
    // never a fabricated Beary user or a substitute for unconfirmed identity.
    static func confirmedAccount() -> Int? {
        let session = SessionManager.shared
        let id = session.currentUser?.id ?? SessionManager.localAccountId
        guard (id > 0 || (id == SessionManager.localAccountId && session.isConfirmedLocalGuest)),
              session.confirmsCleanupOwner(id, revision: session.mcpSessionRevision, scope: .transport) else { return nil }
        return id
    }
    static func owns(_ author: Int?, account: Int) -> Bool {
        if account == SessionManager.localAccountId { return author == nil || author == account }
        return account > 0 && author == account
    }
    final class Grant: @unchecked Sendable {
        let round = UUID()
        let account: Int
        let target: String
        let auth = BearyAPI.shared.authEpoch // local-first: allow local identity fence only
        let route = BearySyncRouter.iCloudEpoch
        let session = SessionManager.shared.currentSessionGeneration
        let revision = SessionManager.shared.mcpSessionRevision
        private let lock = NSLock()
        private var retired = false
        private var task: URLSessionTask?
        private let localOnly: Bool
        init(_ c: Config, localOnly: Bool = false) {
            account = c.account; target = c.target; self.localOnly = localOnly
        }
        var valid: Bool { !BearyCloudKitSync.isEnabled && localOwnerValid }
        var localOwnerValid: Bool {
            (localOnly || BearyWebDAV.trial) && BearyWebDAV.dataAvailable && BearyWebDAV.confirmedAccount() == account &&
            SessionManager.shared.confirmsCleanupOwner(account,revision:revision,scope:.transport) && session == SessionManager.shared.currentSessionGeneration &&
            BearyAPI.shared.authEpoch == auth && // local-first: allow local identity fence only
            route == BearySyncRouter.iCloudEpoch && lock.withLock { !retired }
        }
        func admit(_ action: () -> Bool) -> Bool { lock.withLock { !retired && action() } }
        // Called only inside Owner.commit -> admit with the grant locked.
        func launchAdmitted(_ t: URLSessionTask) -> Bool {
            guard !localOnly, task == nil, !retired else { return false }
            task = t
            t.resume()
            return true
        }
        func finish(_ t: URLSessionTask) { lock.withLock { if task === t { task = nil } } }
        func revoke() {
            let active = lock.withLock { retired = true; return task }
            active?.cancel()
        }
    }
    private static let availabilityLock = NSLock()
    private static var unlocked:Bool?
    static var dataAvailable:Bool {
        _ = revokeObservers
        if let known = availabilityLock.withLock({ unlocked }) { return known }
        if !Thread.isMainThread {
            DispatchQueue.main.async { _ = BearyWebDAV.dataAvailable }
            return false
        }
        let value = MainActor.assumeIsolated { UIApplication.shared.isProtectedDataAvailable }
        return availabilityLock.withLock { if unlocked == nil { unlocked = value };return unlocked == true }
    }
    private static let revokeObservers = [UIApplication.protectedDataWillBecomeUnavailableNotification,
        UIApplication.protectedDataDidBecomeAvailableNotification, BearyLocalClearDurableState.didBeginNotification,
        UIApplication.didEnterBackgroundNotification, UIApplication.didBecomeActiveNotification, UIApplication.willTerminateNotification].map { name in
        NotificationCenter.default.addObserver(forName:name,object:nil,queue:nil) { _ in
            if name == UIApplication.didBecomeActiveNotification {
                resumeInterruptedKick()
                return
            }
            if name == UIApplication.didEnterBackgroundNotification {
                stopTransfer(background: true)
                return
            }
            if name == UIApplication.protectedDataDidBecomeAvailableNotification {
                availabilityLock.withLock { unlocked = true };return
            }
            if name == UIApplication.protectedDataWillBecomeUnavailableNotification { availabilityLock.withLock { unlocked = false } }
            cancel()
        }
    }
    static var trial: Bool {
        #if DEBUG
        return (Bundle.main.object(forInfoDictionaryKey: "BearyDAVDeviceTrial") as? String) == "YES"
        #elseif !targetEnvironment(simulator)
        return BearyDistributionChannel.isAppStore(channel: BearyDistributionChannel.current)
            && BearyDistributionChannel.isCurrentTestFlight
        #else
        return false
        #endif
    }
    static let changed = Notification.Name("BearyDAVActivity")
    private static let queue = DispatchQueue(label: "Beary.DAV2", qos: .utility)
    private static let mutex = NSLock()
    private static var last: (Grant,String)?
    static func lastStatus(_ account: Int) -> String? {
        guard let (grant,message) = mutex.withLock({ last }), grant.account == account, grant.valid else { return nil }
        return message
    }
    private static var active: Grant?
    static var running: Bool { mutex.withLock { active != nil } }
    private struct ManualReceipt {
        let grant: Grant
        let sequence: UUID
        let storage: DAVStorageIdentity
        let generation: UUID?
    }
    private static var manualReceipt: ManualReceipt?
    static func hasManualReceipt(_ config: Config) -> Bool {
        guard let receipt = mutex.withLock({ manualReceipt }) else { return false }
        return receipt.grant.valid && receipt.grant.account == config.account &&
            receipt.grant.target == config.target && receipt.storage == config.storage &&
            receipt.storage.route == config.route && receipt.generation == config.credentialGeneration &&
            receipt.sequence == config.sequence
    }

    // Keep only a route-specific consent ID and local session identity on interruption.
    private struct Kick {
        let account: Int
        let revision: UUID
        let consent: UUID
    }
    private static var pendingKick: UUID?
    private static var queued: Kick?
    private static var scheduledActive: Kick?
    private static var interrupted: Kick?

    static func scheduleAutomatic(_ account: Int) {
        enqueue(account, resuming: nil)
    }
    private static func resumeInterruptedKick() {
        let kick = mutex.withLock { () -> Kick? in
            defer { interrupted = nil }
            return interrupted
        }
        if let kick { enqueue(kick.account, resuming: kick) }
    }
    private static func enqueue(_ account: Int, resuming: Kick?) {
        guard trial, !BearyCloudKitSync.isEnabled, confirmedAccount() == account else { return }
        _ = revokeObservers
        let manager = SessionManager.shared
        let session = manager.currentSessionGeneration
        let revision = manager.mcpSessionRevision
        guard resuming == nil || resuming?.revision == revision else { return }
        let token = UUID()
        mutex.withLock { pendingKick = token; queued = nil }
        queue.async {
            guard mutex.withLock({ pendingKick == token }),
                  manager.currentSessionGeneration == session, manager.mcpSessionRevision == revision,
                  confirmedAccount() == account, !BearyCloudKitSync.isEnabled,
                  !BearyPaths.restoreAdmission.blocked, !BearySyncPreferences.autoSyncBlockedByWifiOnly(),
                  let config = try? Config.read(account), config.automaticAllowed,
                  let consent = config.consent, resuming == nil || resuming?.consent == consent.id,
                  (try? config.readIdentity()) == consent.storage else { return }
            let kick = Kick(account: account, revision: revision, consent: consent.id)
            mutex.withLock { if pendingKick == token { queued = kick } }
            queue.asyncAfter(deadline: .now() + 1) {
                guard mutex.withLock({ pendingKick == token }), (try? Config.read(account)) == config else {
                    mutex.withLock { if pendingKick == token { pendingKick = nil; queued = nil } }
                    return
                }
                DispatchQueue.main.async {
                    guard mutex.withLock({ pendingKick == token }),
                          manager.currentSessionGeneration == session, manager.mcpSessionRevision == revision,
                          confirmedAccount() == account, !BearyCloudKitSync.isEnabled,
                          !BearyPaths.restoreAdmission.blocked, !BearySyncPreferences.autoSyncBlockedByWifiOnly(),
                          UIApplication.shared.applicationState == .active,
                          !DAVLocalDispatch.intercept(.kick, account: account),
                          BearyEntrySync.shared.resolveRoad(accountId: account).kind == .local else {
                        mutex.withLock { if pendingKick == token { pendingKick = nil; queued = nil } }
                        return
                    }
                    startRound(config, token: token) { _ in }
                }
            }
        }
    }
    static func cancel() { stopTransfer(background: false) }
    private static func stopTransfer(background: Bool) {
        let grant = mutex.withLock { () -> Grant? in
            interrupted = background ? (queued ?? scheduledActive) : nil
            if !background { manualReceipt = nil; last = nil }
            pendingKick = nil
            queued = nil
            scheduledActive = nil
            return active
        }
        grant?.revoke()
        BearyDAVWire.forgetWriteProof()
        BearyDAVTransport.retire()
    }

    static func changeAutomatic(_ config: Config, enabled: Bool, completion: @escaping (String) -> Void) {
        let grant = Grant(config)
        guard (enabled ? grant.valid : grant.localOwnerValid), mutex.withLock({ () -> Bool in
            guard active == nil else { return false }
            pendingKick = nil
            queued = nil
            interrupted = nil
            active = grant
            return true
        }) else { completion(NSLocalizedString("settings.sync.dav_status0", comment: "")); return }
        BearyBroadcast.post(name: changed, object: nil)
        queue.async {
            let message: String
            do {
                try config.setAutomatic(enabled, grant: grant)
                if !enabled {
                    BearyDAVWire.forgetWriteProof()
                    BearyDAVTransport.retire()
                    mutex.withLock { manualReceipt = nil; last = nil }
                }
                message = enabled ? NSLocalizedString("settings.sync.dav_auto_on", comment: "")
                    : NSLocalizedString("settings.sync.dav_auto_paused", comment: "")
            } catch let check as BearyDAVWire.WriteCheck { message = check.message }
              catch { message = NSLocalizedString("settings.sync.dav_save_failed", comment: "") }
            mutex.withLock { pendingKick = nil; queued = nil; active = nil }
            DispatchQueue.main.async {
                BearyBroadcast.post(name: changed, object: nil)
                completion((enabled ? grant.valid : grant.localOwnerValid) ? message : NSLocalizedString("settings.sync.dav_status8", comment: ""))
                grant.revoke()
            }
        }
    }
    static func syncManually(_ config: Config, completion: @escaping (String) -> Void) {
        startRound(config, token: nil, completion: completion)
    }

    private static func startRound(_ config: Config, token: UUID?, completion: @escaping (String) -> Void) {
        let scheduled = token != nil
        let grant = Grant(config)
        guard grant.valid, mutex.withLock({ () -> Bool in
            guard active == nil else { return false }
            if let token {
                guard pendingKick == token, let kick = queued, kick.account == config.account,
                      kick.revision == grant.revision, config.automaticAllowed,
                      config.consent?.id == kick.consent else { return false }
                scheduledActive = kick
            } else { manualReceipt = nil }
            pendingKick = nil
            queued = nil
            interrupted = nil
            active = grant; return true
        }) else { completion(NSLocalizedString("settings.sync.dav_status0", comment: "")); return }
        BearyBroadcast.post(name: changed, object: nil)
        queue.async {
            var result = NSLocalizedString("settings.sync.dav_status1", comment: "")
            let transport = BearyDAVTransport(config)
            var completed = false
            var remoteSequence: UUID?
            do {
                remoteSequence = try transport.round(config, manualGrant: grant, scheduled: scheduled, approval: {
                    grant.valid && (!scheduled || !BearySyncPreferences.autoSyncBlockedByWifiOnly())
                })
                if grant.valid {
                    completed = true
                    result = remoteSequence == nil
                        ? NSLocalizedString("settings.sync.dav_local_finished", comment: "")
                        : NSLocalizedString("settings.sync.dav_manual_verified", comment: "")
                }
            } catch DAVGeneration.Fault.unsupportedDateMove { result = NSLocalizedString("settings.sync.dav_date_conflict", comment: "") }
              catch let check as BearyDAVWire.WriteCheck { result = check.message }
              catch DAVGeneration.Fault.competing { result = NSLocalizedString("settings.sync.dav_status3", comment: "") }
              catch DAVGeneration.Fault.incomplete { result = NSLocalizedString("settings.sync.dav_status4", comment: "") }
              catch DAVGeneration.Fault.forbidden { result = NSLocalizedString("settings.sync.dav_status7", comment: "") }
              catch BearyDAVWire.Failure.conflict { result = NSLocalizedString("settings.sync.dav_status3", comment: "") }
              catch { }
            let message = grant.valid ? result : NSLocalizedString("settings.sync.dav_status8", comment: "")
            var receipt: ManualReceipt?
            if !scheduled, completed, let remoteSequence, grant.valid, let latest = try? Config.read(config.account),
               latest.route == config.route, latest.target == config.target,
               latest.credentialGeneration == config.credentialGeneration, latest.storage == config.storage,
               let storage = latest.storage, let sequence = latest.sequence, sequence == remoteSequence {
                receipt = ManualReceipt(grant: grant, sequence: sequence, storage: storage,
                                        generation: latest.credentialGeneration)
            }
            mutex.withLock {
                if !scheduled { manualReceipt = receipt }
                scheduledActive = nil
                last = (grant,message)
                active = nil
            }
            DispatchQueue.main.async {
                BearyBroadcast.post(name: changed, object: nil)
                if completed,grant.valid,!BearyPaths.restoreAdmission.blocked,
                   BearyWebDAV.confirmedAccount() == config.account {
                    BearyBroadcast.post(name:DAVLocalDispatch.released,object:nil,userInfo:["accountId":config.account])
                }
                completion(message)
            }
        }
    }
    static func run(_ config: Config, add: Bool, scheduledRun: Bool = false, completion: @escaping (String) -> Void) {
        _ = revokeObservers
        let grant = Grant(config)
        guard grant.valid, mutex.withLock({ () -> Bool in
            guard active == nil else { return false }
            active = grant
            return true
        }) else { completion(NSLocalizedString("settings.sync.dav_status0", comment: "")); return }
        BearyBroadcast.post(name: changed, object: nil)
        let owner = Owner(webDAV: grant)
        queue.async {
            var result = NSLocalizedString("settings.sync.dav_status1", comment: "")
            do {
                guard owner.current() else { throw F.stale }
                let lease = try DAVProcessLease(Config.url(config.account).deletingLastPathComponent(),"round")
                defer { withExtendedLifetime(lease) {} }
                let saved = try Config.read(config.account)
                guard add ? saved == nil : saved == config else { throw F.stale }
                let root = try Config.url(config.account).deletingLastPathComponent()
                if try DAVStageOwner.pending(root) {
                    guard !add,let identity = config.storage else { throw F.conflict }
                    _ = try DAVStageOwner.inspect(root,config:config,identity:identity)
                }
                if !add {
                    guard let identity = config.storage,try config.readIdentity() == identity,!config.needsRecoveryChoice else { throw F.stale }
                }
                if add,config.account == SessionManager.localAccountId,
                   BearyEntrySyncStore.strictSyncOwners(accountId:config.account) == nil {
                    guard BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:config.account,{
                        guard owner.current(),let pin = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                        return BearyLocalClearDurableState.withLocalMutation(owner.original.mutation,{
                            BearyEntrySyncStore.initializeDAVEmptyArchive(accountId:config.account,source:pin,authorized:{owner.current()})
                        }) == true
                    }) else { throw F.partial }
                }
                guard config.transaction == nil, config.receipt == nil,
                      let source = BearyEntrySyncStore.RowSnapshot.capture(),
                      let admission = BearyEntrySync.diaryAdmission(accountId:config.account),
                      let entries = BearyEntrySyncStore.strictSyncOwners(accountId:config.account),
                      let trash = BearyTrashSyncStore.completeExportItems(accountId:config.account) else { throw F.partial }
                var c = config
                func request(_ method:String,_ path:String,_ data:Data? = nil,_ tag:String? = nil) throws -> BearyDAVWire.Reply {
                    guard admission.current,source.current(),owner.current() else { throw F.stale }
                    return try BearyDAVWire.request(config,owner,method,path,body:data,condition:tag,pin:source)
                }
                let collection = try request("PROPFIND","",Data("<d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/></d:prop></d:propfind>".utf8))
                guard collection.status == 207, try BearyDAVCollection.verify(collection.data,base:BearyDAVWire.directory(c.endpoint)) else { throw F.invalid }
                let graph = DAVGeneration(library:hash(Data("Beary14.library".utf8)+config.key),key:SymmetricKey(data:config.key)) { path,body,condition in
                    let r = try request(body == nil ? "GET":"PUT",path,body,condition)
                    return .init(status:r.status,bytes:r.data,tag:body == nil ? try r.strong() : "")
                }
                if add && c.create {
                    try BearyDAVWire.verifyWrites(config, owner, pin: source) { admission.current }
                    let rows = Dictionary(uniqueKeysWithValues:DAVGeneration.kinds.map { ($0,[DAVGeneration.Row]()) })
                    _ = try graph.publish(rows,revision:UUID().uuidString,base:nil)
                } else { _ = try graph.read() }
                if add {
                    c.excluded = Set(entries.compactMap(\.id)).union(trash.map(\.id)).union(admission.excluded)
                    c.create = false; c.automatic = false;c.storage = try c.readIdentity(create:true)
                    try c.save(add:true,owner:owner,source:source)
                }
                result = NSLocalizedString("settings.sync.dav_connection_verified", comment: "")

            } catch let check as BearyDAVWire.WriteCheck { result = check.message }
              catch F.conflict { result = NSLocalizedString("settings.sync.dav_status3", comment: "") }
              catch F.partial { result = NSLocalizedString("settings.sync.dav_status4", comment: "") }
              catch F.limit { result = NSLocalizedString("settings.sync.dav_status5", comment: "") }
              catch F.denied { result = NSLocalizedString("settings.sync.dav_status6", comment: "") }
              catch F.stale { result = NSLocalizedString("settings.sync.dav_status7", comment: "") }
              catch {}
            let message = grant.valid ? result : NSLocalizedString("settings.sync.dav_status8", comment: "")
            mutex.withLock { last = (grant,message); active = nil }
            DispatchQueue.main.async {
                BearyBroadcast.post(name: changed, object: nil)
                completion(message)
            }
        }
    }


    struct Owner {
        let grant: Grant
        let original: BearyEntrySync.RefetchOwner
        init(webDAV: Grant) { grant = webDAV; original = .init(accountId: webDAV.account, davLocal: webDAV.account == SessionManager.localAccountId) }
        func current() -> Bool { grant.valid && original.current() }
        func commit(_ source: BearyEntrySyncStore.RowSnapshot, install: () -> Bool) -> Bool {
            original.commit(source) { grant.admit(install) }
        }
    }
    struct Note: Codable, Equatable {
        let id: String
        let born: Int
        let edited: Int
        let title: String?
        let body: String?
        func revision() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return hash(try encoder.encode(self))
        }
        func matches(_ entry: Entry) -> Bool {
            entry.id == id && entry.createdAt == born && entry.content == body && entry.title == title && (entry.updatedAt ?? born) == edited
        }
    }
    struct Head: Codable {
        let parent: String?
        let records: [String:String]
    }
    struct Receipt: Codable, Equatable {
        let target: String
        let account: Int
        let route: UUID
        let round: UUID
        let generation: Int
        let epoch: Int
        let tip: String
        let revisions: [String:String]
    }
    enum Action: Equatable { case equal, send, receive }
    static func decide(_ local: String?, _ remote: String?, _ base: String?) throws -> Action {
        if local == remote { return .equal }
        if remote == base && local != nil { return .send }
        if local == base && remote != nil { return .receive }
        throw F.conflict
    }
    static func eligible(_ e: Entry, _ c: Config) -> Bool {
        guard let stamp = e.createdAt, (stamp > c.start || c.applied?.revisions[e.id ?? ""] != nil || c.transaction?.rows.contains(where: { $0.matches(e) }) == true), e.authorId == c.account,
              !e.isSample, !e.isPlaceholder, !e.isDeviceOnly, !e.isArchived, !e.isFaceLocked,
              e.quoteId == nil, e.quote == nil, e.images?.isEmpty != false, e.liveVideos?.isEmpty != false,
              e.voiceKey == nil, e.videoKey == nil, e.videoPosterKey == nil else { return false }
        return true
    }

}


final class BearyDAVTransport: BearySyncTransport {
    private static let lock = NSLock()
    private static var selectedTransport: BearyDAVTransport?
    private static var generation = 0
    static var epoch: Int { lock.withLock { generation } }
    static func retire() {
        let old = lock.withLock { () -> BearyDAVTransport? in
            generation &+= 1
            defer { selectedTransport = nil }
            return selectedTransport
        }
        old?.lifecycle?.revoke()
    }
    static func selected(_ account: Int) -> BearyDAVTransport? {
        guard BearyWebDAV.trial, BearyWebDAV.dataAvailable,!BearyCloudKitSync.isEnabled,
              let config = try? BearyWebDAV.Config.read(account),config.storage != nil,(try? config.readIdentity()) == config.storage,config.automaticAllowed,BearyWebDAV.confirmedAccount() == account else { return nil }
        return lock.withLock {
            if let old = selectedTransport, old.route == config.route, old.account == account, old.isAvailable, old.consentID == config.consent?.id { return old }
            selectedTransport?.lifecycle?.revoke()
            generation &+= 1
            let new = BearyDAVTransport(config)
            selectedTransport = new
            return new
        }
    }
    let transportKind: BearySyncTransportKind = .webDAV
    let lifecycle: BearyTransportLifetime? = BearyTransportLifetime()
    let account: Int
    let route: UUID
    private let consentID: UUID?
    let owner: BearyEntrySync.RefetchOwner
    init(_ c: BearyWebDAV.Config) {
        consentID = c.consent?.id
        account = c.account
        route = c.route
        owner = .init(accountId:c.account,davLocal:c.account == SessionManager.localAccountId)
    }
    var isAvailable: Bool { BearyWebDAV.dataAvailable && isLifecycleActive && owner.current() && !BearyCloudKitSync.isEnabled }
    func synchronize(force: Bool) {
        guard isAvailable, let config = try? BearyWebDAV.Config.read(account),config.route == route,
              config.automaticAllowed, config.consent?.id == consentID, force || !BearySyncPreferences.autoSyncBlockedByWifiOnly() else { return }
        pageQueue.async { [self] in
            do {
                do { try round(config) }
                catch DAVGeneration.Fault.competing {
                    guard let next = try BearyWebDAV.Config.read(account),next.route == route,next.roundJournal != nil,isAvailable else { throw DAVGeneration.Fault.competing }
                    try round(next)
                }
            }
            catch { BearyLog.debug(tag:"BearyEntrySync",message:"DAV round remains unconfirmed") }
        }
    }
    private func reconcile(_ configuration:BearyWebDAV.Config) {
        inventory({ [self] _,s -> [(Entry,Int?)] in
            guard let entries = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                  let admission = BearyEntrySync.diaryAdmission(accountId:account) else { throw DAVGeneration.Fault.forbidden }
            let remote = Dictionary(uniqueKeysWithValues:s.rows["entry",default:[]].map { ($0.id,$0) })
            var configuration = configuration
            if let pending = configuration.davPending {
                guard pending.route == route else { throw DAVGeneration.Fault.forbidden }
                if remote[pending.id].map({ BearyWebDAV.hash($0.body) }) == pending.desired {
                    guard let source = BearyEntrySyncStore.RowSnapshot.capture(),admission.current,isAvailable,
                          admission.permits(.attachment,pending.id) else { throw DAVGeneration.Fault.forbidden }
                    let grant = BearyWebDAV.Grant(configuration); defer { grant.revoke() }
                    configuration.davPending = nil
                    var base = configuration.davBase ?? [:]; base[pending.id] = pending.desired; configuration.davBase = base
                    try configuration.save(add:false,owner:BearyWebDAV.Owner(webDAV:grant),source:source)
                }
            }
            var plan = [(Entry,Int?)]()
            for entry in entries.sorted(by:{ ($0.id ?? "") < ($1.id ?? "") }) {
                guard let id = entry.id,!configuration.excluded.contains(id),BearyWebDAV.owns(entry.authorId,account:account),
                      (entry.createdAt ?? 0) > configuration.start,entry.isContentExposable,!entry.isDeviceOnly,
                      admission.permits(.attachment,id),entry.isLocked != true,entry.quoteId == nil,entry.quote == nil else { continue }
                let localHash = BearyWebDAV.hash(try DAVGeneration.encode(entry))
                let remoteHash = remote[id].map { BearyWebDAV.hash($0.body) }
                if localHash == remoteHash { continue }
                guard remoteHash == configuration.davBase?[id] else { throw DAVGeneration.Fault.competing }
                let prior = try remote[id]?.value(Entry.self)
                plan.append((entry,prior?.updatedAt))
            }
            if let pending = configuration.davPending { return plan.filter { $0.0.id == pending.id } }
            return plan
        }) { [weak self] result in
            guard let self,case .success(let plan) = result else { return }
            self.advance(plan[...],remainingRetries:1)
        }
    }
    private func advance(_ rows:ArraySlice<(Entry,Int?)>,remainingRetries:Int) {
        guard let (entry,baseline) = rows.first,let id = entry.id,let content = entry.content,isAvailable else { return }
        sendRow(id,content,entry.title,entry.images ?? [],create:baseline == nil,baseline:baseline) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success: self.advance(rows.dropFirst(),remainingRetries:remainingRetries)
            case .failure(.network(let error)):
                if remainingRetries > 0,let failure = error as? DAVGeneration.Fault,case .competing = failure {
                    self.advance(rows,remainingRetries:remainingRetries-1)
                }
            default: break
            }
        }
    }
    private var unavailable: APIError { .network(URLError(.unsupportedURL)) }
    func fetchEntries(
        scope: BearyAPI.Scope, // local-first: allow protocol scope type only, no server request
        limit: Int,
        before: Int?,
        beforeId: String?,
        since: Int?,
        sinceId: String?,
        vis: String?,
        forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        guard limit > 0, since == nil, vis == nil else { completion(.failure(unavailable)); return }
        loadPage(limit:limit,before:before,beforeId:beforeId,only:nil) { result in
            completion(result.map { EntryList(entries:$0) })
        }
    }
    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        loadPage(limit:1,before:nil,beforeId:nil,only:id) { result in
            completion(result.flatMap { values in
                guard let first = values.first else { return .failure(.network(URLError(.fileDoesNotExist))) }
                return .success(first)
            })
        }
    }
    private let pageQueue = DispatchQueue(label:"Beary.DAV.read")
    private var pinned: String?
    private func inventory<T>(writing: Bool = false, _ action:@escaping (DAVGeneration, DAVGeneration.Snapshot)throws -> T,
                              _ completion:@escaping (Result<T,APIError>) -> Void) {
        pageQueue.async { [self] in
            do {
                let lease = try DAVProcessLease(BearyWebDAV.Config.url(account).deletingLastPathComponent(),"round")
                defer { withExtendedLifetime(lease) {} }
                guard isAvailable, let config = try BearyWebDAV.Config.read(account),config.route == route,
                      config.automaticAllowed, config.consent?.id == consentID, config.davInstall == nil,config.roundJournal == nil,config.storage != nil,try config.readIdentity() == config.storage,
                      let source = BearyEntrySyncStore.RowSnapshot.capture(),
                      let admission = BearyEntrySync.diaryAdmission(accountId:account) else { throw BearyWebDAV.F.stale }
                let grant = BearyWebDAV.Grant(config)
                defer { grant.revoke() }
                let requestOwner = BearyWebDAV.Owner(webDAV:grant)
                let library = BearyWebDAV.hash(Data("Beary14.library".utf8) + config.key)
                let graph = DAVGeneration(library:library,key:SymmetricKey(data:config.key)) { [self] path,body,tag in
                    guard isAvailable,source.current(),admission.current,let current = try BearyWebDAV.Config.read(account),current.route == route,current.automaticAllowed, current.consent == config.consent, current.credentialGeneration == config.credentialGeneration else { throw BearyWebDAV.F.stale }
                    let reply = try BearyDAVWire.request(config,requestOwner,body == nil ? "GET":"PUT",path,body:body,condition:tag,pin:source)
                    return .init(status:reply.status,bytes:reply.data,tag:body == nil ? try reply.strong() : "")
                }
                let snapshot = try graph.read()
                guard let live = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                      let trash = BearyTrashSyncStore.completeExportItems(accountId:account) else { throw BearyWebDAV.F.partial }
                let blocked = admission.excluded.union(config.excluded)
                    .union(live.filter { !$0.isContentExposable || $0.isDeviceOnly || $0.isLocked == true }.compactMap(\.id))
                    .union(trash.filter { !$0.isContentExposable || !$0.isSyncable }.map(\.id))
                for kind in ["entry","trash"] {
                    guard blocked.isDisjoint(with:snapshot.rows[kind,default:[]].map(\.id)) else { throw BearyWebDAV.F.stale }
                }
                if writing {
                    try BearyDAVWire.verifyWrites(config, requestOwner, pin: source) { [self] in
                        guard isAvailable, admission.current, let saved = try? BearyWebDAV.Config.read(account)
                        else { return false }
                        return saved.route == route && saved.automaticAllowed && saved.consent == config.consent && saved.credentialGeneration == config.credentialGeneration
                    }
                    try graph.requireHead(snapshot)
                }
                let value = try action(graph,snapshot)
                guard isAvailable,source.current(),admission.current,requestOwner.current() else { throw BearyWebDAV.F.stale }
                completion(.success(value))
            } catch { completion(.failure(.network(error))) }
        }
    }
    private func loadPage(limit:Int,before:Int?,beforeId:String?,only:String?,completion:@escaping (Result<[Entry],APIError>) -> Void) {
        inventory({ [self] _,snapshot in
            guard before == nil || pinned == snapshot.tip else { throw DAVGeneration.Fault.competing }
            if only == nil { pinned = snapshot.tip }
            let rows = try snapshot.rows["entry",default:[]].filter { only == nil || only == $0.id }.map { try $0.value(Entry.self) }
            return Self.page(rows,before:before,id:beforeId,limit:limit)
        },completion)
    }
    static func page(_ rows:[Entry],before:Int?,id:String?,limit:Int) -> [Entry] {
        let ordered = rows.sorted { ($0.createdAt ?? 0,$0.id ?? "") > ($1.createdAt ?? 0,$1.id ?? "") }
        return Array(ordered.filter { row in
            guard let before else { return true }
            return (row.createdAt ?? 0,row.id ?? "") < (before,id ?? "")
        }.prefix(max(0,limit)))
    }
    private var trashTip:String?
    func fetchTrash(before:String?,beforeId:String?,completion:@escaping (Result<TrashPage,APIError>) -> Void) {
        inventory({ [self] _,snapshot in
            guard before == nil || trashTip == snapshot.tip else { throw DAVGeneration.Fault.competing }
            trashTip = snapshot.tip
            let rows = try snapshot.rows["trash",default:[]].map { try $0.value(TrashItem.self) }
            let sorted = rows.sorted { ($0.deletedAt ?? 0,$0.id) > ($1.deletedAt ?? 0,$1.id) }
            guard let cutoff = Int(before ?? String(Int.max)) else { throw DAVGeneration.Fault.incomplete }
            let values = sorted.filter { ($0.deletedAt ?? 0,$0.id) < (cutoff,beforeId ?? "") }
            return TrashPage(items:Array(values.prefix(50)),hasMore:values.count > 50)
        },completion)
    }
    func syncBookmarks(_ local:[BearyBookmarkSyncRecord],completion:@escaping (Result<[BearyBookmarkSyncRecord],APIError>) -> Void) {
        inventory(writing: true, { graph,s in
            let remote = try s.rows["bookmark",default:[]].map { try $0.value(BearyBookmarkSyncRecord.self) }
            let merged = BearyBookmarkSyncRecord.merge(local:local,remote:remote).sorted { $0.entryId < $1.entryId }
            if merged == remote { return remote }
            guard let admission = BearyEntrySync.diaryAdmission(accountId:self.account), local.allSatisfy({ admission.permits(.bookmark,$0.entryId) }) else { throw DAVGeneration.Fault.forbidden }
            var rows = s.rows
            rows["bookmark"] = try merged.map { try DAVGeneration.Row($0.entryId,$0) }
            let final = try graph.publish(rows,revision:UUID().uuidString,base:s)
            return try final.rows["bookmark",default:[]].map { try $0.value(BearyBookmarkSyncRecord.self) }
        },completion)
    }
    func syncPurges(_ local:[BearyPurgeSyncRecord],completion:@escaping (Result<[BearyPurgeSyncRecord],APIError>) -> Void) {
        inventory({ _,s in
            let remote = try s.rows["purge",default:[]].map { try $0.value(BearyPurgeSyncRecord.self) }
            guard BearyPurgeSyncRecord.merge(local:local,remote:remote).sorted(by:{ $0.entryId < $1.entryId }) == remote else { throw DAVGeneration.Fault.incomplete }
            return remote
        },completion)
    }
    func syncAttachments(_ local:[BearyAttachmentSyncRecord],completion:@escaping (Result<[BearyAttachmentSyncRecord],APIError>) -> Void) {
        inventory({ [self] graph,s in
            let remote = try s.rows["attachment",default:[]].map { try $0.value(BearyAttachmentSyncRecord.self) }
            let merged = BearyAttachmentSyncRecord.merge(local:local,remote:remote)
            guard merged == remote else { throw DAVGeneration.Fault.incomplete }
            for record in remote where record.deleted == 0 {
                guard let url = BearyDiaryAttachmentStore.presentByteURL(record,accountId:account),url.isFileURL else { throw DAVGeneration.Fault.incomplete }
                let handle = try FileHandle(forReadingFrom:url)
                defer { try? handle.close() }
                var digest = SHA256(), count:Int64 = 0
                while let part = try handle.read(upToCount:1<<20),!part.isEmpty {
                    digest.update(data:part); count += Int64(part.count)
                }
                guard count == record.size,digest.finalize().map({ String(format:"%02x",$0) }).joined() == record.contentHash else { throw DAVGeneration.Fault.incomplete }
            }
            return remote
        },completion)
    }
    func syncBooks(_ local:BearyBookSyncSet,completion:@escaping (Result<BearyBookSyncSet,APIError>) -> Void) {
        inventory({ graph,s in
            var remote = BearyBookSyncSet()
            remote.books = try s.rows["book",default:[]].map { try $0.value(BearyBookSyncRecord.self) }
            remote.assignments = try s.rows["assignment",default:[]].map { try $0.value(BearyBookAssignmentRecord.self) }
            guard local.books.allSatisfy(remote.books.contains),local.assignments.allSatisfy(remote.assignments.contains) else { throw DAVGeneration.Fault.incomplete }
            for hash in remote.books.compactMap(\.coverHash) {
                guard let row = s.rows["media"]?.first(where:{ $0.id == hash }) else { throw DAVGeneration.Fault.incomplete }
                var data = Data()
                try graph.verify(row,s.revision) { guard data.count + $0.count <= 8<<20 else { throw DAVGeneration.Fault.incomplete }; data.append($0) }
                remote.coverDataByHash[hash] = data
            }
            remote.confirmedLiveStamps = Dictionary(uniqueKeysWithValues:remote.books.filter { $0.deleted == 0 }.map { ($0.bookId,$0.updatedAt) })
            remote.confirmedDeleteStamps = Dictionary(uniqueKeysWithValues:remote.books.filter { $0.deleted != 0 }.map { ($0.bookId,$0.updatedAt) })
            return remote
        },completion)
    }
    // Transport arguments identify an existing authoritative row. Never build a
    // replacement from the lossy argument list, or publish an unowned blob.
    private func sendRow(_ id:String,_ content:String,_ title:String?,_ images:[String],
                         create:Bool,baseline:Int?,completion:@escaping (Result<Void,APIError>) -> Void) {
        inventory(writing: true, { [self] graph,s in
            guard let c = try BearyWebDAV.Config.read(account),c.route == route,!c.excluded.contains(id),
                  let admission = BearyEntrySync.diaryAdmission(accountId:account),admission.permits(.attachment,id),
                  let match = BearyEntrySyncStore.strictSyncOwners(accountId:account)?.filter({ $0.id == id }),match.count == 1,
                  let entry = match.first,BearyWebDAV.owns(entry.authorId,account:account),entry.isContentExposable,entry.isLocked != true,
                  !entry.isDeviceOnly,entry.quote == nil,entry.quoteId == nil,(entry.createdAt ?? 0) > c.start,
                  entry.content == content,entry.title == title,(entry.images ?? []) == images else { throw DAVGeneration.Fault.forbidden }
            var rows = s.rows
            let previous = rows["entry"]?.first { $0.id == id }
            var refs = Set(images)
            if let live = entry.liveVideos { refs.formUnion(live.values) }
            refs.formUnion([entry.voiceKey,entry.videoKey,entry.videoPosterKey].compactMap { $0 })
            let canonical = try DAVGeneration.Row(id,entry,Array(refs))
            if previous == canonical { return () }
            guard previous.map({ BearyWebDAV.hash($0.body) }) == c.davBase?[id] else { throw DAVGeneration.Fault.competing }
            if let previous {
                let old = try previous.value(Entry.self)
                guard !create,old.createdAt == entry.createdAt,let baseline,old.updatedAt == baseline,
                      (entry.updatedAt ?? 0) > baseline else { throw DAVGeneration.Fault.competing }
            } else if !create { throw DAVGeneration.Fault.competing }
            rows["entry"]?.removeAll { $0.id == id }
            rows["entry",default:[]].append(canonical)
            rows["entry"]?.sort { $0.id < $1.id }
            guard admission.current else { throw DAVGeneration.Fault.forbidden }
            let revision = UUID().uuidString
            let missing = refs.subtracting(rows["media",default:[]].map(\.id))
            if !missing.isEmpty {
                guard let others = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                      let trash = BearyTrashSyncStore.completeExportItems(accountId:account) else { throw DAVGeneration.Fault.forbidden }
                func disjoint(_ e:Entry) -> Bool {
                    var keys = Set(e.images ?? [])
                    if let live = e.liveVideos { keys.formUnion(live.values) }
                    keys.formUnion([e.voiceKey,e.videoKey,e.videoPosterKey].compactMap { $0 })
                    return missing.isDisjoint(with:keys)
                }
                guard others.allSatisfy({ $0.id == id || disjoint($0) }),
                      trash.allSatisfy({ missing.isDisjoint(with:$0.imageKeys ?? []) && ($0.entrySnapshot.map(disjoint) ?? true) }) else { throw DAVGeneration.Fault.forbidden }
                for h in missing.sorted() {
                    guard let file = BearyCloudKitSync.localMediaFileURL(forKey:h),
                          BearyCloudKitSync.verifyMediaFile(at:file,expectedHash:h),admission.current else { throw DAVGeneration.Fault.incomplete }
                    let handle = try FileHandle(forReadingFrom:file); defer { try? handle.close() }
                    let media = try graph.upload(mime:"application/octet-stream",revision:revision) {
                        guard admission.current else { throw DAVGeneration.Fault.forbidden }
                        return try handle.read(upToCount:1<<20)
                    }
                    guard media.id == h else { throw DAVGeneration.Fault.incomplete }
                    rows["media",default:[]].append(media)
                }
                rows["media"]?.sort { $0.id < $1.id }
            }
            guard var journal = try BearyWebDAV.Config.read(account),journal.route == route,journal.automaticAllowed,
                  let source = BearyEntrySyncStore.RowSnapshot.capture(),admission.current else { throw DAVGeneration.Fault.forbidden }
            let grant = BearyWebDAV.Grant(journal); defer { grant.revoke() }
            let bound = BearyWebDAV.Owner(webDAV:grant)
            let next = BearyWebDAV.hash(canonical.body)
            let intent = BearyWebDAV.Config.RowIntent(route:route,parent:s.tip,id:id,desired:next,revision:revision)
            if let old = journal.davPending,old.id != id || old.desired != next { throw DAVGeneration.Fault.competing }
            journal.davPending = intent
            try journal.save(add:false,owner:bound,source:source)
            let confirmed = try graph.publish(rows,revision:revision,base:s)
            guard confirmed.rows["entry"]?.contains(canonical) == true,source.current(),isAvailable else { throw DAVGeneration.Fault.incomplete }
            var base = journal.davBase ?? [:];base[id] = next
            journal.davBase = base;journal.davPending = nil
            try journal.save(add:false,owner:bound,source:source)
            return ()
        },completion)
    }
    func publishEntry(
        content: String,
        images: [String],
        weather: String?,
        quoteId: String?,
        published: Int?,
        mentionedUserId: Int?,
        title: String?,
        clientReq: String,
        locationName: String?,
        locationDistrict: String?,
        locationLatitude: Double?,
        locationLongitude: Double?,
        locationCountry: String?,
        locationRegion: String?,
        locationCity: String?,
        locationStreet: String?,
        temperature: Int?,
        liveVideos: [String: String]?,
        imgDims: [String: [Int]]?,
        visibility: String?,
        tags: [String]?,
        date: String?,
        timeZoneName: String?,
        video: EntryVideo?,
        publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        sendRow(clientReq,content,title,images,create:true,baseline:nil) { result in
            completion(result.map { BearyPublishResult(id:clientReq,publishAt:nil,editDeadline:nil,deduped:nil) })
        }
    }
    func updateEntry(
        id: String,
        content: String,
        images: [String],
        weather: String?,
        quoteId: String?,
        title: String?,
        mentionedUserId: Int?,
        clearMentioned: Bool,
        locationName: String?,
        locationDistrict: String?,
        clearLocationName: Bool,
        clearLocationDistrict: Bool,
        locationLatitude: Double?,
        locationLongitude: Double?,
        clearLocationCoords: Bool,
        locationCountry: String?,
        locationRegion: String?,
        locationCity: String?,
        locationStreet: String?,
        clearLocationDetail: Bool,
        temperature: Int?,
        liveVideos: [String: String]?,
        tags: [String]?,
        baselineUpdatedAt: Int?,
        force: Bool,
        silentImageSwap: Bool,
        video: EntryVideo?,
        clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        sendRow(id,content,title,images,create:false,baseline:baselineUpdatedAt,completion:completion)
    }
    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        inventory(writing: true, { [self] graph,s in
            guard let admission = BearyEntrySync.diaryAdmission(accountId:account),admission.permitsTrash(id),
                  let trash = BearyTrashSyncStore.completeExportItems(accountId:account)?.filter({ $0.id == id }),trash.count == 1,
                  let item = trash.first,item.isContentExposable,item.isSyncable,let copy = item.entrySnapshot,
                  let old = s.rows["entry"]?.first(where:{ $0.id == id }),
                  try DAVGeneration.encode(copy) == old.body else { throw DAVGeneration.Fault.competing }
            var rows = s.rows
            rows["entry"]?.removeAll { $0.id == id }
            rows["trash",default:[]].append(try DAVGeneration.Row(id,item,old.dependencies))
            rows["trash"]?.sort { $0.id < $1.id }
            _ = try graph.publish(rows,revision:UUID().uuidString,base:s)
            return ()
        },completion)
    }
    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        inventory({ [self] _,s in
            guard let table = BearyTombstoneStore.strictBackupVoiceTombstones(accountId:account),table[id] == .purge,
                  s.rows["purge"]?.contains(where:{ $0.id == id }) == true else { throw DAVGeneration.Fault.incomplete }
            return ()
        },completion)
    }
    private func mediaReceipt(_ hash:String,_ companion:String?,completion:@escaping (Result<BearyUploadResult,APIError>) -> Void) {
        inventory({ _,snapshot in
            let keys = Set(snapshot.rows["media",default:[]].map(\.id))
            guard keys.contains(hash),companion.map(keys.contains) ?? true else { throw DAVGeneration.Fault.incomplete }
            return BearyUploadResult(key:hash,liveKey:companion,libraryFull:nil,duplicate:true)
        },completion)
    }
    func downloadMedia(_ hash:String,completion:@escaping (Result<Void,APIError>) -> Void) {
        inventory({ [self] graph,s in
            guard let row = s.rows["media"]?.first(where:{ $0.id == hash }),
                  let source = BearyEntrySyncStore.RowSnapshot.capture(),
                  s.rows["entry",default:[]].contains(where:{ $0.dependencies.contains(hash) }) else { throw DAVGeneration.Fault.incomplete }
            guard var c = try BearyWebDAV.Config.read(account),c.route == route,c.automaticAllowed,
                  c.publication == nil,c.clearPlan == nil,c.davPending == nil,
                  let identity = c.storage,try c.readIdentity() == identity,
                  let admission = BearyTombstonePropagation.CleanupAdmission.capture(account,scope:.transport),
                  let cleanup = BearyEntrySync.diaryAdmission(accountId:account) else { throw DAVGeneration.Fault.forbidden }
            let root = try BearyWebDAV.Config.url(account).deletingLastPathComponent()
            let grant = BearyWebDAV.Grant(c);defer { grant.revoke() }
            let ticket = BearyWebDAV.Owner(webDAV:grant)
            func current() -> Bool {
                guard self.isAvailable,source.current(),ticket.current(),admission.valid(self.account),cleanup.current,
                      let latest = try? BearyWebDAV.Config.read(self.account),latest.sequence == c.sequence,
                      latest.route == self.route,latest.automaticAllowed,(try? latest.readIdentity()) == identity else { return false }
                return true
            }
            let binding = try identity.binding
            let stage = C.Stage(operation:c.staged?.operation ?? UUID(),binding:binding,hashes:[hash])
            guard c.staged == nil || (c.singleMedia == hash && c.staged == stage) else { throw G.Fault.competing }
            let claim = try DAVStageOwner.reserve(root,config:c,identity:identity,stage:stage,valid:current)
            if c.staged == nil {
                c.staged = stage;c.singleMedia = hash;c.installBinding = binding
                try c.save(add:false,owner:ticket,source:source)
            }
            let dir = DAVClearPlan.stage(root,stage.operation)
            if try DAVClearPlan.inode(dir,directory:true) == nil {
                guard current(),claim.node == nil else { throw G.Fault.competing }
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.protectionKey:FileProtectionType.complete])
            }
            var pinned = try claim.pin(root,key:c.key,valid:current)
            let size = try row.value(G.Media.self).size
            try pinned.receive(root,key:c.key,hash:hash,size:size,valid:current) { consume in
                try graph.verify(row,s.revision,consume)
            }
            let temp = dir.appendingPathComponent(hash)
            try graph.requireHead(s)
            guard current(),
                  BearyCloudKitSync.installDAVMedia(from:temp,hash:hash,admit:{ commit in current() && self.owner.commit(source,install:commit) }),
                  let file = BearyCloudKitSync.localMediaFileURL(forKey:hash),
                  BearyCloudKitSync.verifyMediaFile(at:file,expectedHash:hash) else { throw G.Fault.incomplete }
            try DAVStageOwner.cleanup(root,config:c,identity:identity,valid:current)
            c.singleMedia = nil;c.staged = nil;c.installBinding = nil
            try c.save(add:false,owner:ticket,source:source)
            return ()
        },completion)
    }
    func uploadImage(
        dataUrl: String,
        width: Int,
        height: Int,
        thumbDataUrl: String?,
        videoDataUrl: String?,
        fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        func decode(_ url:String) -> Data? {
            guard let comma = url.firstIndex(of:","),url[..<comma].hasSuffix(";base64") else { return nil }
            return Data(base64Encoded:String(url[url.index(after:comma)...]))
        }
        guard let data = decode(dataUrl),videoDataUrl == nil || videoDataUrl.flatMap(decode) != nil else { completion(.failure(unavailable));return nil }
        mediaReceipt(BearyWebDAV.hash(data),videoDataUrl.flatMap(decode).map(BearyWebDAV.hash),completion:completion)
        return nil
    }
    func uploadMedia(
        data: Data,
        mimeType: String,
        width: Int,
        height: Int,
        thumbData: Data?,
        liveVideoData: Data?,
        fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        mediaReceipt(BearyWebDAV.hash(data),liveVideoData.map(BearyWebDAV.hash),completion:completion)
    }
    func uploadMediaFile(
        fileURL: URL,
        mimeType: String,
        duration: Int,
        width: Int,
        height: Int,
        fileSize: Int,
        posterData: Data,
        resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        guard fileURL.isFileURL,!isCancelled() else { completion(.failure(unavailable)); return }
        pageQueue.async { [self] in
            do {
                let handle = try FileHandle(forReadingFrom:fileURL)
                defer { try? handle.close() }
                var hash = SHA256(),count = 0
                while let part = try handle.read(upToCount:1<<20),!part.isEmpty {
                    guard !isCancelled(),isAvailable else { throw DAVGeneration.Fault.forbidden }
                    hash.update(data:part);count += part.count
                }
                guard count == fileSize else { throw DAVGeneration.Fault.incomplete }
                let key = hash.finalize().map { String(format:"%02x",$0) }.joined()
                let poster = posterData.isEmpty ? nil : BearyWebDAV.hash(posterData)
                mediaReceipt(key,poster) { result in
                    guard !isCancelled() else { completion(.failure(.network(URLError(.cancelled)))); return }
                    completion(result.map { _ in BearyMediaUploadSuccess(key:key,posterKey:poster) })
                }
            } catch { completion(.failure(.network(error))) }
        }
    }
}

// The remote graph has no account bucket or device-specific key in its AAD.
struct DAVGeneration {
    enum Fault: Error { case incomplete, competing, forbidden, unsupportedDateMove }
    struct Reply { let status:Int; let bytes:Data; let tag:String }
    typealias IO = (String,Data?,String?) throws -> Reply
    let library:String
    let key:SymmetricKey
    let io:IO
    static let kinds = ["entry","trash","attachment","book","assignment","bookmark","purge","withdrawal","media"]
    struct Row: Codable, Equatable {
        let id:String
        let body:Data
        let dependencies:[String]
        init<T:Encodable>(_ id:String,_ value:T,_ dependencies:[String] = []) throws {
            self.id = id; self.body = try DAVGeneration.encode(value); self.dependencies = dependencies.sorted()
        }
        func value<T:Decodable>(_ type:T.Type) throws -> T { try JSONDecoder().decode(type,from:body) }
    }
    struct Media:Codable { let mime:String; let size:Int64; let chunks:[String]; let revision:String }
    struct Page:Codable { let hash:String; let count:Int; let revision:String? }
    struct Root:Codable { let pages:[Page]; let count:Int; let digest:String }
    struct Descriptor:Codable {
        let schema:Int; let libraryID:String; let generation:String; let parent:String?; let parentRevision:String?
        let roots:[String:Root]; let completeProof:String
    }
    struct Pointer:Codable { let generation:String; let digest:String }
    typealias Inventory = [String:[Row]]
    struct Snapshot { let rows:Inventory; let tip:String; let tag:String; let revision:String; let parent:String?; let roots:[String:Root] }
    static func encode<T:Encodable>(_ value:T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    func aad(_ kind:String,_ id:String,_ rev:String) throws -> Data {
        try Self.encode(["beary14",library,kind,id,rev])
    }
    func seal(_ data:Data,_ kind:String,_ id:String,_ rev:String) throws -> Data {
        guard let cipher = try AES.GCM.seal(data,using:key,authenticating:aad(kind,id,rev)).combined else { throw Fault.incomplete }
        return cipher
    }
    func open(_ bytes:Data,_ kind:String,_ id:String,_ rev:String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:key,authenticating:aad(kind,id,rev))
    }
    func get(_ name:String) throws -> Reply {
        let r = try io("beary14-"+name,nil,nil)
        guard r.status == 200, r.tag.count >= 2, r.tag.first == "\"", r.tag.last == "\"",
              r.bytes.count <= 12<<20, name == "head" || BearyWebDAV.hash(r.bytes) == name else { throw Fault.incomplete }
        return r
    }
    func object(_ data:Data,_ type:String,_ id:String,_ rev:String) throws -> String {
        let body = try seal(data,type,id,rev), hash = BearyWebDAV.hash(body)
        guard body.count <= 12<<20 else { throw Fault.incomplete }
        let put = try io("beary14-"+hash,body,"*")
        guard [200,201,204,412].contains(put.status),try get(hash).bytes == body else { throw Fault.incomplete }
        return hash
    }
    func upload(mime:String,revision:String,next:() throws -> Data?) throws -> Row {
        var chunks = [String](), hash = SHA256(), size:Int64 = 0
        while let block = try next() {
            guard !block.isEmpty,block.count <= 1<<20,chunks.count < 16384 else { throw Fault.incomplete }
            hash.update(data:block); size += Int64(block.count)
            chunks.append(try object(block,"chunk",String(chunks.count),revision))
        }
        guard size > 0,!mime.isEmpty else { throw Fault.incomplete }
        return try Row(hash.finalize().map { String(format:"%02x",$0) }.joined(),Media(mime:mime,size:size,chunks:chunks,revision:revision))
    }
    func verify(_ row:Row,_ revision:String,_ stage:(Data)throws -> Void) throws {
        let m = try row.value(Media.self)
        guard !m.mime.isEmpty,m.size > 0,m.chunks.count <= 16384 else { throw Fault.incomplete }
        var hash = SHA256(), size:Int64 = 0
        for (i,h) in m.chunks.enumerated() {
            let bytes = try open(get(h).bytes,"chunk",String(i),m.revision)
            guard !bytes.isEmpty,bytes.count <= 1<<20 else { throw Fault.incomplete }
            hash.update(data:bytes); size += Int64(bytes.count); try stage(bytes)
        }
        guard size == m.size,hash.finalize().map({ String(format:"%02x",$0) }).joined() == row.id else { throw Fault.incomplete }
    }
    func validate(_ rows:Inventory,_ revision:String) throws {
        guard Set(rows.keys) == Set(Self.kinds) else { throw Fault.incomplete }
        let live = Set(rows["entry",default:[]].map(\.id)), trash = Set(rows["trash",default:[]].map(\.id))
        let owners = live.union(trash), media = Set(rows["media",default:[]].map(\.id))
        let books = Set(rows["book",default:[]].map(\.id))
        guard live.isDisjoint(with:trash), owners.isDisjoint(with:(rows["purge",default:[]]+rows["withdrawal",default:[]]).map(\.id)),
              Set(rows.values.flatMap { $0.flatMap(\.dependencies) }) == media else { throw Fault.incomplete }
        func refs(_ e:Entry) -> Set<String> {
            var result = Set(e.images ?? [])
            if let videos = e.liveVideos { result.formUnion(videos.values) }
            result.formUnion([e.videoKey,e.videoPosterKey,e.voiceKey].compactMap { $0 })
            return result
        }
        func safe(_ e:Entry) -> Bool { e.isContentExposable && !e.isDeviceOnly && e.isLocked != true && e.quote == nil && e.quoteId == nil }
        for (kind,list) in rows {
            guard list.count <= 65536,list.map(\.id) == Set(list.map(\.id)).sorted() else { throw Fault.incomplete }
            for r in list {
                guard !r.id.isEmpty,r.id.utf8.count <= 512 else { throw Fault.incomplete }
                let valid:Bool
                switch kind {
                case "entry": let e = try r.value(Entry.self); valid = safe(e) && e.id == r.id && refs(e) == Set(r.dependencies)
                case "trash": let t = try r.value(TrashItem.self); valid = t.id == r.id && t.isContentExposable && t.isSyncable && Set(t.imageKeys ?? []).union(t.entrySnapshot.map(refs) ?? []) == Set(r.dependencies) && (t.entrySnapshot.map { safe($0) && $0.id == t.id } ?? true)
                case "attachment":
                    let a = try r.value(BearyAttachmentSyncRecord.self)
                    valid = a.attachmentId == r.id && owners.contains(a.entryId) && (a.deleted != 0 || r.dependencies == [a.contentHash])
                case "book": let b = try r.value(BearyBookSyncRecord.self); valid = b.bookId == r.id && (b.coverHash.map { r.dependencies.contains($0) } ?? true)
                case "assignment": let a = try r.value(BearyBookAssignmentRecord.self); valid = a.entryId == r.id && owners.contains(r.id) && (a.deleted != 0 || books.contains(a.bookId ?? ""))
                case "bookmark": valid = try r.value(BearyBookmarkSyncRecord.self).entryId == r.id && owners.contains(r.id)
                case "purge": valid = try r.value(BearyPurgeSyncRecord.self).entryId == r.id
                case "withdrawal": valid = try r.value(String.self) == r.id
                case "media": try verify(r,revision) { _ in }; valid = r.dependencies.isEmpty
                default: valid = false
                }
                guard valid else { throw Fault.forbidden }
            }
        }
    }
    func requireHead(_ expected: Snapshot) throws {
        let head = try get("head")
        let pointer = try JSONDecoder().decode(Pointer.self, from: open(head.bytes,"head",library,"14"))
        if head.tag == expected.tag, pointer.digest != expected.tip || pointer.generation != expected.revision {
            BearyDAVWire.forgetWriteProof()
            throw BearyDAVWire.WriteCheck.unsupported
        }
        guard head.tag == expected.tag, pointer.digest == expected.tip,
              pointer.generation == expected.revision else { throw Fault.competing }
    }

    func publish(_ rows:Inventory,revision:String,base:Snapshot?) throws -> Snapshot {
        try validate(rows,revision)
        var roots = [String:Root]()
        for kind in Self.kinds {
            let list = rows[kind,default:[]]; var pages = [Page]()
            for start in stride(from:0,to:list.count,by:32) {
                let slice = Array(list[start..<min(start+32,list.count)])
                if let previous = base?.roots[kind]?.pages,previous.indices.contains(pages.count),
                   let old = base?.rows[kind],old.count >= start+slice.count,
                   previous[pages.count].count == slice.count,Array(old[start..<(start+slice.count)]) == slice,
                   let oldRevision = base?.revision {
                    let page = previous[pages.count]
                    pages.append(Page(hash:page.hash,count:page.count,revision:page.revision ?? oldRevision))
                    continue
                }
                let hash = try object(Self.encode(slice),kind,String(pages.count),revision)
                pages.append(Page(hash:hash,count:slice.count,revision:revision))
            }
            roots[kind] = Root(pages:pages,count:list.count,digest:BearyWebDAV.hash(try Self.encode(pages)))
        }
        let descriptor = Descriptor(schema:14,libraryID:library,generation:revision,parent:base?.tip,parentRevision:base?.revision,roots:roots,completeProof:BearyWebDAV.hash(try Self.encode(roots)))
        let tip = try object(Self.encode(descriptor),"descriptor",library,revision)
        let head = try seal(Self.encode(Pointer(generation:revision,digest:tip)),"head",library,"14")
        if let base { try requireHead(base) }
        let put = try io("beary14-head",head,base?.tag ?? "*")
        if put.status == 412 { throw Fault.competing }
        guard [200,201,204].contains(put.status) else { throw Fault.incomplete }
        let after = try read()
        guard after.tip == tip,after.rows == rows else { throw Fault.incomplete }
        if let base, base.tip != after.tip, base.tag == after.tag {
            BearyDAVWire.forgetWriteProof()
            throw BearyDAVWire.WriteCheck.unsupported
        }
        return after
    }
    typealias PageReader = (String,Int,String,() throws -> Data) throws -> Data
    func read(_ resume:PageReader? = nil) throws -> Snapshot {
        let first = try get("head"), decoder = JSONDecoder()
        let p = try decoder.decode(Pointer.self,from:open(first.bytes,"head",library,"14"))
        let d = try decoder.decode(Descriptor.self,from:open(get(p.digest).bytes,"descriptor",library,p.generation))
        guard d.schema == 14,d.libraryID == library,d.generation == p.generation,Set(d.roots.keys) == Set(Self.kinds),
              try BearyWebDAV.hash(Self.encode(d.roots)) == d.completeProof else { throw Fault.incomplete }
        var rows = Inventory()
        var ordinal = 0
        for kind in Self.kinds {
            guard let root = d.roots[kind] else { throw Fault.incomplete }
            guard root.pages.count <= 2048,try BearyWebDAV.hash(Self.encode(root.pages)) == root.digest else { throw Fault.incomplete }
            var list = [Row]()
            for (i,page) in root.pages.enumerated() {
                let bytes = try resume?(p.digest,ordinal,page.hash,{ try self.get(page.hash).bytes }) ?? get(page.hash).bytes
                guard BearyWebDAV.hash(bytes) == page.hash else { throw Fault.incomplete }
                ordinal += 1
                let part = try decoder.decode([Row].self,from:open(bytes,kind,String(i),page.revision ?? p.generation))
                guard (1...32).contains(part.count),part.count == page.count else { throw Fault.incomplete }
                list += part
            }
            guard list.count == root.count else { throw Fault.incomplete }; rows[kind] = list
        }
        try validate(rows,p.generation)
        let last = try get("head")
        if first.tag == last.tag, first.bytes != last.bytes {
            BearyDAVWire.forgetWriteProof()
            throw BearyDAVWire.WriteCheck.unsupported
        }
        guard first.tag == last.tag,first.bytes == last.bytes else { throw Fault.competing }
        return Snapshot(rows:rows,tip:p.digest,tag:last.tag,revision:p.generation,parent:d.parent,roots:d.roots)
    }
}

extension DAVGeneration {
    struct RoundJournal: Codable, Equatable {
        let route:UUID
        let parent:String
        let validator:String
        let head:Data
        let objects:[String:Data]
        let inputs:[String:String]
        let clear:Int
        var cursor = 0
        func requireOwner(_ expectedRoute:UUID,_ expectedClear:Int,_ expectedInputs:[String:String]) throws {
            guard route == expectedRoute,clear == expectedClear,inputs == expectedInputs else { throw Fault.forbidden }
        }
    }
    static func empty() -> Inventory { Dictionary(uniqueKeysWithValues:kinds.map { ($0,[]) }) }
    static func fingerprint(_ r:Row) throws -> String { BearyWebDAV.hash(try encode(r)) }
    static func stamps(_ rows:Inventory) throws -> [String:String] {
        var result = [String:String]()
        for kind in kinds {
            for r in rows[kind,default:[]] {
                let k = kind+"/"+r.id
                guard result.updateValue(try fingerprint(r),forKey:k) == nil else { throw Fault.incomplete }
            }
        }
        return result
    }
    static func references(_ e:Entry) -> [String] {
        var set = Set(e.images ?? [])
        if let live = e.liveVideos { set.formUnion(live.values) }
        set.formUnion([e.voiceKey,e.videoKey,e.videoPosterKey].compactMap { $0 })
        return set.sorted()
    }
    // The day writer has one physical day slot and cannot safely move a row
    // between two archives. Reject that transition before preparing a round,
    // staging bytes or creating the durable publication cut. Same-day time
    // changes use the existing single-file CAS. Trash restoration still has
    // an exact original creation-time receipt.
    static func entryDay(_ entry:Entry) -> String? {
        guard let created = entry.createdAt else { return nil }
        return BearyBeijingDay.dayKey(ofMs:created,tzName:entry.tzName)
    }
    static func requireInstallableTransition(from before:Inventory,to after:Inventory) throws {
        var oldEntries = [String:Entry](),oldTrash = [String:Entry]()
        for row in before["entry",default:[]] {
            let entry = try row.value(Entry.self)
            guard oldEntries.updateValue(entry,forKey:row.id) == nil else { throw Fault.incomplete }
        }
        for row in before["trash",default:[]] {
            let item = try row.value(TrashItem.self)
            guard let snapshot = item.entrySnapshot,snapshot.id == row.id,
                  oldTrash.updateValue(snapshot,forKey:row.id) == nil else { throw Fault.incomplete }
        }
        let ids = Set(["entry","trash","purge","withdrawal"].flatMap { after[$0,default:[]].map(\.id) })
        guard ids.allSatisfy(BearyDiaryAttachmentStore.isValidSyncId) else { throw Fault.forbidden }
        for row in after["entry",default:[]] {
            let entry = try row.value(Entry.self)
            guard let day = entryDay(entry) else { throw Fault.incomplete }
            if let prior = oldEntries[row.id],entryDay(prior) != day { throw Fault.unsupportedDateMove }
            if let prior = oldTrash[row.id],prior.createdAt != entry.createdAt { throw Fault.unsupportedDateMove }
        }
        for row in after["trash",default:[]] {
            let item = try row.value(TrashItem.self)
            guard let snapshot = item.entrySnapshot,snapshot.id == row.id,entryDay(snapshot) != nil else { throw Fault.incomplete }
        }
        for row in after["attachment",default:[]] {
            guard try BearyDiaryAttachmentStore.isValidSyncRecord(row.value(BearyAttachmentSyncRecord.self)) else { throw Fault.incomplete }
        }
        // With prepared media descriptors, fail before staging an oversize
        // book cover instead of blocking the archive at install().
        let covers = Set(try books(after).books.compactMap(\.coverHash))
        for row in after["media",default:[]] where covers.contains(row.id) {
            guard try row.value(Media.self).size <= 8<<20 else { throw Fault.incomplete }
        }
    }
    static func books(_ rows:Inventory) throws -> BearyBookSyncSet {
        BearyBookSyncSet(books:try rows["book",default:[]].map { try $0.value(BearyBookSyncRecord.self) },
                         assignments:try rows["assignment",default:[]].map { try $0.value(BearyBookAssignmentRecord.self) })
    }
    // The remote generation remains complete. A book may be retained there
    // without being authorized for this device's local installation or readback.
    struct BookScope:Codable,Equatable {
        let standalone:Bool?
        let legacy:Set<String>
        let associated:Set<String>
        let denied:Set<String>
    }
    // A physical book snapshot uses the local list offset, not the authenticated
    // remote generation's ordinal. Compare all other book fields exactly.
    // This is only for DAV local install/readback, never remote signatures,
    // round input stamps, or the durable before/after plan.
    static func localBookContent(_ record:BearyBookSyncRecord) -> BearyBookSyncRecord {
        var content = record;content.sortOrder = 0
        return content
    }
    static func localReadbackStamps(_ rows:Inventory) throws -> [String:String] {
        var normalized = rows
        normalized["book"] = try rows["book",default:[]].map { row in
            try Row(row.id,localBookContent(row.value(BearyBookSyncRecord.self)),row.dependencies)
        }
        return try stamps(normalized)
    }
    static func associatedBooks(_ rows:Inventory) throws -> Set<String> {
        Set(try books(rows).assignments.filter { $0.deleted == 0 }.compactMap(\.bookId))
    }
    static func bookProjection(_ rows:Inventory,scope:BookScope) throws -> Inventory {
        var result = rows
        let set = try books(rows)
        let assignments = set.assignments.filter { !scope.denied.contains($0.bookId ?? "") }
        let used = Set(assignments.filter { $0.deleted == 0 }.compactMap(\.bookId))
        let allowed = Set(set.books.filter { row in
            !scope.denied.contains(row.bookId) && (used.contains(row.bookId) || scope.standalone == true ||
              (scope.standalone == nil && scope.legacy.contains(row.bookId)) ||
              (row.deleted == 1 && scope.associated.contains(row.bookId)))
        }.map(\.bookId))
        result["book"] = rows["book",default:[]].filter { allowed.contains($0.id) }
        let assignmentIDs = Set(assignments.filter { $0.bookId == nil || allowed.contains($0.bookId ?? "") }.map(\.entryId))
        result["assignment"] = rows["assignment",default:[]].filter { assignmentIDs.contains($0.id) }
        let needed = Set(result.filter { $0.key != "media" }.values.flatMap { $0.flatMap(\.dependencies) })
        result["media"] = rows["media",default:[]].filter { needed.contains($0.id) }
        return result
    }
    static func merge(_ local:Inventory,_ remote:Inventory,base:[String:String]) throws -> Inventory {
        _ = try stamps(local); _ = try stamps(remote)
        var result = empty()
        func records<T:Decodable>(_ rows:Inventory,_ kind:String,_ type:T.Type) throws -> [T] {
            try rows[kind,default:[]].map { try $0.value(type) }
        }
        let purges = try BearyPurgeSyncRecord.merge(local:records(local,"purge",BearyPurgeSyncRecord.self),remote:records(remote,"purge",BearyPurgeSyncRecord.self))
        result["purge"] = try purges.map { try Row($0.entryId,$0) }
        let removed = Set(purges.map(\.entryId))
        let withdrawn = Set((local["withdrawal",default:[]]+remote["withdrawal",default:[]]).map(\.id)).subtracting(removed)
        result["withdrawal"] = try withdrawn.map { try Row($0,$0) }
        func owners(_ rows:Inventory) throws -> [String:(String,Row)] {
            var out = [String:(String,Row)]()
            for k in ["entry","trash"] {
                for r in rows[k,default:[]] {
                    guard out.updateValue((k,r),forKey:r.id) == nil else { throw Fault.incomplete }
                }
            }
            return out
        }
        let l = try owners(local),r = try owners(remote)
        let ids = Set(l.keys).union(r.keys).subtracting(removed).subtracting(withdrawn)
        for id in ids {
            guard let a = l[id] ?? r[id],let b = r[id] ?? l[id] else { throw Fault.incomplete }
            let selected:(String,Row)
            if a == b { selected = a }
            else if try fingerprint(a.1) == base[a.0+"/"+id] { selected = b }
            else if try fingerprint(b.1) == base[b.0+"/"+id] { selected = a }
            else { throw Fault.competing } // preserve both versions until conflict resolution
            result[selected.0,default:[]].append(selected.1)
        }
        let marks = try BearyBookmarkSyncRecord.merge(local:records(local,"bookmark",BearyBookmarkSyncRecord.self),remote:records(remote,"bookmark",BearyBookmarkSyncRecord.self))
        result["bookmark"] = try marks.filter { ids.contains($0.entryId) }.map { try Row($0.entryId,$0) }
        let docs = try BearyAttachmentSyncRecord.merge(local:records(local,"attachment",BearyAttachmentSyncRecord.self),remote:records(remote,"attachment",BearyAttachmentSyncRecord.self))
        result["attachment"] = try docs.filter { ids.contains($0.entryId) }.map { try Row($0.attachmentId,$0,$0.deleted == 0 ? [$0.contentHash]:[]) }
        let set = try BearyBookSync.mergedSet(local:books(local),remote:books(remote))
        result["book"] = try set.books.map { try Row($0.bookId,$0,$0.coverHash.map { [$0] } ?? []) }
        result["assignment"] = try set.assignments.filter { ids.contains($0.entryId) }.map { try Row($0.entryId,$0) }
        let needed = Set(result.values.flatMap { $0.flatMap(\.dependencies) })
        var index = [String:Row]()
        for row in local["media",default:[]]+remote["media",default:[]] where needed.contains(row.id) { index[row.id] = row }
        result["media"] = Array(index.values)
        for k in kinds { result[k]?.sort { $0.id < $1.id } }
        return result
    }
    // Capture the exact immutable ciphertext and CAS payload without network writes.
    func prepare(base:Snapshot,route:UUID,clear:Int,inputs:[String:String],build:(DAVGeneration,String)throws -> Inventory) throws -> RoundJournal {
        var objects = [String:Data](),head = Data(),budget = 64<<20
        let revision = UUID().uuidString
        let spool = DAVGeneration(library:library,key:key) { name,body,condition in
            if let body {
                guard body.count <= budget else { throw Fault.incomplete }; budget -= body.count
                if name == "beary14-head" { guard condition == base.tag else { throw Fault.competing }; head = body }
                else { objects[name] = body }
                return Reply(status:201,bytes:Data(),tag:"")
            }
            if name == "beary14-head" && !head.isEmpty { return Reply(status:200,bytes:head,tag:"\"pending\"") }
            if let bytes = objects[name] { return Reply(status:200,bytes:bytes,tag:"\"pending\"") }
            return try self.io(name,nil,nil)
        }
        let rows = try build(spool,revision)
        _ = try spool.publish(rows,revision:revision,base:base)
        return RoundJournal(route:route,parent:base.tip,validator:base.tag,head:head,objects:objects,inputs:inputs,clear:clear)
    }
    func replay(_ journal:RoundJournal,allowWrite: Bool = true,checkpoint:(Int)throws -> Void) throws -> Snapshot {
        let names = journal.objects.keys.sorted()
        guard (0...names.count).contains(journal.cursor) else { throw Fault.incomplete }
        let observed = try get("head")
        func confirmPublication() throws -> Snapshot {
            let confirmed = try read()
            let head = try get("head")
            guard head.bytes == journal.head, head.tag == confirmed.tag else { throw Fault.competing }
            if confirmed.tag == journal.validator {
                BearyDAVWire.forgetWriteProof()
                throw BearyDAVWire.WriteCheck.unsupported
            }
            return confirmed
        }
        if observed.bytes == journal.head { return try confirmPublication() }
        guard allowWrite,observed.tag == journal.validator,try read().tip == journal.parent else { throw Fault.competing }
        for (i,name) in names.enumerated() {
            guard let body = journal.objects[name],name == "beary14-"+BearyWebDAV.hash(body) else { throw Fault.incomplete }
            if i >= journal.cursor || (try? get(BearyWebDAV.hash(body)).bytes) != body {
                let reply = try io(name,body,"*")
                guard [200,201,204,412].contains(reply.status) else { throw Fault.incomplete }
            }
            guard try get(BearyWebDAV.hash(body)).bytes == body else { throw Fault.incomplete }
            if i+1 > journal.cursor && ((i+1)%16 == 0 || i+1 == names.count) { try checkpoint(i+1) }
        }
        let latest = try get("head")
        guard latest.bytes == observed.bytes, latest.tag == journal.validator else { throw Fault.competing }
        let put = try io("beary14-head",journal.head,journal.validator)
        if put.status == 412 { throw Fault.competing }
        guard [200,201,204].contains(put.status),try get("head").bytes == journal.head else { throw Fault.incomplete }
        return try confirmPublication()
    }
}

extension BearyDAVTransport {
    private typealias G = DAVGeneration
    private typealias C = BearyWebDAV.Config
    private struct Local {
        var rows = G.empty()
        var files = [String:URL]()
        var covers = [String:Data]()
        var mime = [String:String]()
        var protected = Set<String>()
        var protectedBooks = Set<String>()
    }
    private func bookScope(_ config:C,_ local:Local) throws -> G.BookScope {
        let previous = config.roundBase ?? [:]
        let legacy = config.roundLocalBooks ?? Set(previous.keys.filter { $0.hasPrefix("book/") }.map { String($0.dropFirst(5)) })
        return G.BookScope(standalone:config.includeStandaloneBooks,legacy:legacy,
            associated:(config.roundAssociatedBooks ?? []).union(try G.associatedBooks(local.rows)),denied:local.protectedBooks)
    }
    private func capture(_ config:C) throws -> Local {
        guard let live = BearyEntrySyncStore.strictSyncOwners(accountId:account),
              let trash = BearyTrashSyncStore.completeExportItems(accountId:account),
              let admission = BearyEntrySync.diaryAdmission(accountId:account),
              let marks = BearyBookmarkSyncStore.syncRecordsIfReadable(accountId:account),
              let books = BearyBookSync.shared.davSnapshot(account),
              let tombs = BearyTombstoneStore.strictBackupVoiceTombstones(accountId:account) else { throw G.Fault.incomplete }
        var output = Local(),ids = Set<String>(),deniedMedia = Set<String>()
        let previous = config.roundBase ?? [:]
        func enrolled(_ id:String,_ born:Int?) -> Bool {
            config.incomingIDs?.contains(id) == true || config.enrolled?.contains(id) == true || previous["purge/"+id] != nil || previous["entry/"+id] != nil || previous["trash/"+id] != nil ||
                (!config.excluded.contains(id) && (born ?? 0) > config.start)
        }
        func deny(_ id:String,_ refs:[String]) throws {
            output.protected.insert(id); deniedMedia.formUnion(refs)
            if previous["entry/"+id] != nil || previous["trash/"+id] != nil {
                output.rows["withdrawal",default:[]].append(try G.Row(id,id))
            }
        }
        for var e in live {
            guard let id = e.id else { throw G.Fault.incomplete }
            let refs = G.references(e)
            guard enrolled(id,e.createdAt),BearyWebDAV.owns(e.authorId,account:account),e.isContentExposable,e.isLocked != true,!e.isDeviceOnly,
                  e.quoteId == nil,e.quote == nil,admission.permits(.attachment,id) else { try deny(id,refs);continue }
            guard ids.insert(id).inserted else { throw G.Fault.incomplete }
            e.authorId = nil
            output.rows["entry",default:[]].append(try G.Row(id,e,refs))
        }
        for var t in trash {
            let refs = Set(t.imageKeys ?? []).union(t.entrySnapshot.map(G.references) ?? []).sorted()
            guard enrolled(t.id,t.createdAt),t.isContentExposable,t.isSyncable,admission.permitsTrash(t.id),
                  let e = t.entrySnapshot,BearyWebDAV.owns(e.authorId,account:account),e.isContentExposable,!e.isDeviceOnly,e.isLocked != true,e.quote == nil,e.quoteId == nil else { try deny(t.id,refs);continue }
            guard ids.insert(t.id).inserted else { throw G.Fault.incomplete }
            t.entrySnapshot?.authorId = nil
            output.rows["trash",default:[]].append(try G.Row(t.id,t,refs))
        }
        for p in BearyTombstoneStore.purgeRecords(accountId:account) where tombs[p.entryId] == .purge && enrolled(p.entryId,nil) {
            output.rows["purge",default:[]].append(try G.Row(p.entryId,p))
        }
        output.rows["bookmark"] = try marks.filter { ids.contains($0.entryId) && admission.permits(.bookmark,$0.entryId) }.map { try G.Row($0.entryId,$0) }
        let docs = BearyDiaryAttachmentStore.syncRecords(accountId:account,excludedEntryIds:admission.excluded)
        for a in docs where ids.contains(a.entryId) {
            if a.deleted == 0 {
                guard let url = BearyDiaryAttachmentStore.presentByteURL(a,accountId:account) else { throw G.Fault.incomplete }
                output.files[a.contentHash] = url; output.mime[a.contentHash] = a.mimeType
            }
            output.rows["attachment",default:[]].append(try G.Row(a.attachmentId,a,a.deleted == 0 ? [a.contentHash]:[]))
        }
        guard let allBooks = BearyDiaryBookStore.completeExportState(accountId:account) else { throw G.Fault.incomplete }
        let excludedBooks = Set(allBooks.assignments.filter { !ids.contains($0.key) }.map { $0.value })
        output.protectedBooks = excludedBooks
        let assignments = books.assignments.filter { ids.contains($0.entryId) && !excludedBooks.contains($0.bookId ?? "") }
        output.rows["assignment"] = try assignments.map { try G.Row($0.entryId,$0) }
        output.rows["book"] = try books.books.map { try G.Row($0.bookId,$0,$0.coverHash.map { [$0] } ?? []) }
        output.rows = try G.bookProjection(output.rows,scope:bookScope(config,output))
        let covered = Set(output.rows["book",default:[]].flatMap(\.dependencies))
        output.covers = books.coverDataByHash.filter { covered.contains($0.key) }
        let refs = Set(output.rows.values.flatMap { $0.flatMap(\.dependencies) })
        guard refs.isDisjoint(with:deniedMedia),admission.current else { throw G.Fault.forbidden }
        for h in refs where output.files[h] == nil && output.covers[h] == nil {
            guard let url = BearyCloudKitSync.localMediaFileURL(forKey:h) else { throw G.Fault.incomplete }
            output.files[h] = url
        }
        return output
    }
    private func fill(_ input:G.Inventory,from local:Local,graph:G,revision:String) throws -> G.Inventory {
        var rows = input
        let needed = Set(rows.values.flatMap { $0.flatMap(\.dependencies) }).subtracting(rows["media",default:[]].map(\.id))
        for h in needed.sorted() {
            let row:G.Row
            if let bytes = local.covers[h] {
                var offset = 0
                row = try graph.upload(mime:"image/jpeg",revision:revision) {
                    guard offset < bytes.count else { return nil };let end = min(bytes.count,offset+(1<<20))
                    defer { offset = end };return bytes.subdata(in:offset..<end)
                }
            } else {
                guard let url = local.files[h],url.isFileURL else { throw G.Fault.incomplete }
                let handle = try FileHandle(forReadingFrom:url);defer { try? handle.close() }
                row = try graph.upload(mime:local.mime[h] ?? "application/octet-stream",revision:revision) { try handle.read(upToCount:1<<20) }
            }
            guard row.id == h else { throw G.Fault.incomplete }; rows["media",default:[]].append(row)
        }
        rows["media"]?.sort { $0.id < $1.id };return rows
    }
    // Reopen only the authenticated original installation. No remote request on replay.
    @discardableResult
    fileprivate func round(_ initial:BearyWebDAV.Config,localOnly:Bool = false,resuming:Bool = false,manualGrant:BearyWebDAV.Grant? = nil,scheduled:Bool = false,approval:@escaping () -> Bool = { true }) throws -> UUID? {
        let cleanup = BearyTombstonePropagation.CleanupAdmission.capture(account,scope:.transport)
        let lease = try DAVProcessLease(C.url(account).deletingLastPathComponent(),"round")
        defer { withExtendedLifetime(lease) {} }
        guard manualGrant.map({ $0.account == account && $0.target == initial.target && $0.valid }) ?? true,
              initial.clearPlan == nil,let cleanup,cleanup.valid(account),try C.read(account) == initial,(localOnly || (manualGrant != nil && !scheduled) || initial.automaticAllowed),
              initial.route == route,isAvailable,!initial.needsRecoveryChoice,initial.davPending == nil,initial.transaction == nil,
              let storage = initial.storage,try initial.readIdentity() == storage else { throw G.Fault.forbidden }
        let ownerBinding = try storage.binding
        let cut = try storage.generation
        guard initial.publication == nil || initial.installBinding == ownerBinding else { throw G.Fault.forbidden }
        if initial.installTip != nil || initial.roundJournal != nil || initial.davInstall != nil {
            guard initial.installBinding == ownerBinding,initial.installClear == nil || initial.installClear == cut else { throw G.Fault.forbidden }
        }
        let root = try C.url(account).deletingLastPathComponent()
        if let reservation = try DAVStageOwner.inspect(root,config:initial,identity:storage),initial.staged == nil {
            guard reservation.node == nil,initial.publication == nil else { throw G.Fault.competing }
            try reservation.retire(root,key:initial.key,valid:{ self.isAvailable && cleanup.valid(self.account) && (try? C.read(self.account)) == initial })
        }
        let paused = DAVLocalDispatch.suspended(root)
        if localOnly {
            _ = try DAVLocalDispatch.inspect(initial,root:root,identity:storage,authorized:approval)
        }
        guard approval(),resuming || !DAVLocalDispatch.present(paused) else { throw G.Fault.forbidden }
        var c = initial
        c.installBinding = ownerBinding
        let grant = manualGrant ?? BearyWebDAV.Grant(c, localOnly: localOnly);defer { if manualGrant == nil { grant.revoke() } }
        let ticket = BearyWebDAV.Owner(webDAV:grant)
        func current() -> Bool {
            guard approval(),(resuming || !DAVLocalDispatch.present(paused)),!BearyPaths.restoreAdmission.blocked,self.isAvailable,ticket.current(),cleanup.valid(self.account),
                  (try? initial.readIdentity()) == storage,let latest = try? C.read(self.account) else { return false }
            return latest.route == self.route && latest.storage == storage && latest.sequence == c.sequence && (localOnly || (manualGrant != nil && !scheduled) || (latest.automaticAllowed && latest.consent == initial.consent))
        }
        func publishLocal(_ rows:G.Inventory,_ local:Local,_ plan:C.InstallPlan,_ publication:DAVPublicationCut) throws {
            guard current(),try BearyWebDAV.hash(G.encode(rows)) == publication.digest else { throw G.Fault.competing }
            let scope:G.BookScope
            if let pinned = plan.localBookScope { scope = pinned }
            else {
                // An older authenticated cut can be resumed without applying
                // excluded books. Recover the original denial from the physical
                // assignment index, never turn a nil preference into opt-in.
                guard let all = BearyDiaryBookStore.completeExportState(accountId:account) else { throw G.Fault.incomplete }
                let allowed = Set((plan.before["entry",default:[]]+plan.before["trash",default:[]]+rows["entry",default:[]]+rows["trash",default:[]]).map(\.id)).subtracting(plan.retaining)
                var scoped = local
                scoped.protectedBooks = Set(all.assignments.filter { !allowed.contains($0.key) }.map { $0.value })
                scope = try bookScope(c,scoped)
            }
            guard scope.standalone == c.includeStandaloneBooks else { throw G.Fault.competing }
            let authorizedRows = try G.bookProjection(rows,scope:scope)
            let stage = root.appendingPathComponent(".dav-stage-"+publication.operation.uuidString)
            let claim = try DAVStageOwner.inspect(root,config:c,identity:storage)
            guard claim?.partial == nil,claim?.retirement == nil else { throw G.Fault.competing }
            if let claim {
                let fd = try claim.openStage(root);defer { Darwin.close(fd) }
                for row in rows["media",default:[]] {
                    guard BearyCloudKitSync.isContentHash(row.id),let item = try DAVStageOwner.FileID.at(fd,row.id),
                          claim.completed == nil || claim.completed?[row.id] == item.0 else { throw G.Fault.competing }
                }
            }
            var files = [String:URL]()
            for row in rows["media",default:[]] {
                guard BearyCloudKitSync.isContentHash(row.id) else { throw G.Fault.incomplete }
                let url = stage.appendingPathComponent(row.id)
                guard BearyCloudKitSync.verifyMediaFile(at:url,expectedHash:row.id) else { throw G.Fault.incomplete }
                files[row.id] = url
            }
            guard current(),try C.read(account) == c else { throw G.Fault.forbidden }
            if try !publication.check(root,key:c.key) {
                guard try G.stamps(capture(initial).rows) == plan.image else { throw G.Fault.competing }
                try G.requireInstallableTransition(from:plan.before,to:rows)
            }
            try publication.begin(root,key:c.key)
            func admitted() -> Bool {
                current() && (try? publication.check(root,key:initial.key)) == true
            }
            func persistTerminal(_ p:BearyPurgeSyncRecord) -> Bool {
                do {
                    guard admitted(),var pending = c.davInstall,pending.tip == publication.tip,
                          BearyTombstoneStore.hasDAVBarrier(p,account:self.account),
                          let pin = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                    pending.receipts[p.entryId] = try pending.signingKey(c.key).signature(for:pending.message(p))
                    c.davInstall = pending
                    try c.save(add:false,owner:ticket,source:pin)
                    guard current(),let stored = try C.read(self.account),stored.davInstall == pending,
                          pending.verified(p,key:stored.key) else { return false }
                    return true
                } catch { return false }
            }
            func terminalCurrent(_ p:BearyPurgeSyncRecord) -> Bool {
                guard admitted(),let durable = try? C.read(self.account),let pending = durable.davInstall,
                      pending.tip == publication.tip,pending.route == self.route,pending.clear == cut,
                      pending.verified(p,key:durable.key) else { return false }
                return BearyTombstoneStore.hasDAVBarrier(p,account:self.account)
            }
            guard let claim else { throw G.Fault.forbidden }
            let days = try DAVDayWriter(root:root,key:c.key,claim:claim,authorized:admitted)
            var restores = [String:DAVRestoreJournal]()
            for (id,lease) in plan.restoreHandles ?? [:] {
                guard lease.account == account,lease.id == id,let prior = plan.image["trash/"+id],
                      let target = plan.after["entry/"+id],plan.tip == publication.tip,plan.route == route,
                      plan.clear == cut,c.installBinding == ownerBinding else { throw G.Fault.forbidden }
                let binding = DAVRestoreJournal.Binding(marker:lease,owner:ownerBinding,clear:cut,route:route,
                                                        tip:publication.tip,trash:prior,target:target)
                restores[id] = try DAVRestoreJournal(root:C.url(account).deletingLastPathComponent(),binding:binding,secret:c.key)
            }
            let authorizedHashes = Set(authorizedRows["media",default:[]].map(\.id))
            let authorizedFiles = files.filter { authorizedHashes.contains($0.key) }
            guard BearyPaths.restoreAdmission.beginAttachmentRead() != nil else { throw G.Fault.competing }
            do {
                defer { BearyPaths.restoreAdmission.endAttachmentRead() }
                try install(authorizedRows,days:days,files:authorizedFiles,local:local,base:c.roundBase ?? [:],plan:plan,restores:restores,cleanup:cleanup,current:admitted,
                            persist:persistTerminal,terminal:terminalCurrent)
            }
            guard admitted(),let finalSource = BearyEntrySyncStore.RowSnapshot.capture() else { throw G.Fault.forbidden }
            var readConfig = c
            readConfig.roundLocalBooks = Set(authorizedRows["book",default:[]].map(\.id))
            readConfig.roundAssociatedBooks = scope.associated.union(try G.associatedBooks(authorizedRows))
            let reread = try capture(readConfig)
            let expected = try G.localReadbackStamps(authorizedRows),observed = try G.localReadbackStamps(reread.rows)
            let excluded = Set((rows["purge",default:[]]+rows["withdrawal",default:[]]).map(\.id))
            guard excluded.isDisjoint(with:(reread.rows["entry",default:[]]+reread.rows["trash",default:[]]).map(\.id)) else { throw G.Fault.incomplete }
            for (key,value) in observed where !key.hasPrefix("withdrawal/") {
                guard expected[key] == value else { throw G.Fault.incomplete }
            }
            for (key,value) in expected where !key.hasPrefix("media/") && !key.hasPrefix("withdrawal/") {
                guard observed[key] == value else { throw G.Fault.incomplete }
            }
            guard admitted(),restores.values.allSatisfy({ $0.phase == .done }) else { throw G.Fault.incomplete }
            var retired = [String:String]()
            for journal in restores.values {
                guard let hash = try DAVClearPlan.digest(journal.url) else { throw G.Fault.incomplete }
                retired[journal.url.lastPathComponent] = hash
            }
            c.retiringJournals = retired
            c.roundLocalBooks = readConfig.roundLocalBooks;c.roundAssociatedBooks = readConfig.roundAssociatedBooks
            c.roundBase = try G.stamps(rows);c.roundTip = publication.tip;c.installTip = nil;c.installClear = nil;c.incomingIDs = nil;c.davInstall = nil;c.localTarget = nil
            try c.save(add:false,owner:ticket,source:finalSource)
            guard current() else { throw G.Fault.forbidden }
            try DAVStageOwner.cleanup(root,config:c,identity:storage,valid:current)
            c.publication = nil;c.installBinding = nil;c.staged = nil;c.retiringJournals = nil
            try c.save(add:false,owner:ticket,source:finalSource)
        }
        if let single = c.singleMedia {
            guard !localOnly,c.publication == nil,c.staged?.hashes == [single],c.staged?.binding == ownerBinding,
                  let pin = BearyEntrySyncStore.RowSnapshot.capture(),current() else { throw G.Fault.forbidden }
            try DAVStageOwner.cleanup(root,config:c,identity:storage,valid:current)
            c.singleMedia = nil;c.staged = nil;c.installBinding = nil
            try c.save(add:false,owner:ticket,source:pin)
            return nil
        }
        if let publication = initial.publication {
            if localOnly { guard try publication.check(root,key:initial.key),approval() else { throw G.Fault.forbidden } }
            try BearyPaths.restoreAdmission.withDAVPublication {
                guard current(),publication.binding == ownerBinding else { throw G.Fault.forbidden }
                if let pending = initial.davInstall,let rows = initial.localTarget {
                    guard pending.tip == publication.tip,initial.installTip == pending.tip,pending.route == route,
                          pending.account == account,pending.clear == cut,try G.stamps(rows) == pending.after,
                          try G.stamps(pending.before) == pending.image else { throw G.Fault.competing }
                    var local = Local();local.rows = pending.before;local.protected = pending.retaining
                    try publishLocal(rows,local,pending,publication)
                } else {
                    guard c.davInstall == nil,c.localTarget == nil,c.installTip == nil,c.roundTip == publication.tip else { throw G.Fault.competing }
                    guard current() else { throw G.Fault.forbidden }
                    try DAVStageOwner.cleanup(root,config:c,identity:storage,valid:current)
                    c.publication = nil;c.installBinding = nil;c.staged = nil;c.retiringJournals = nil
                    guard let pin = BearyEntrySyncStore.RowSnapshot.capture(),current() else { throw G.Fault.forbidden }
                    try c.save(add:false,owner:ticket,source:pin)
                }
            }

            return nil
        }
        guard !localOnly,!BearyPaths.restoreAdmission.blocked,c.davInstall == nil,c.installTip == nil,current() else { throw G.Fault.forbidden }
        guard let source = BearyEntrySyncStore.RowSnapshot.capture() else { throw G.Fault.forbidden }
        let graph = G(library:BearyWebDAV.hash(Data("Beary14.library".utf8)+c.key),key:SymmetricKey(data:c.key)) { path,data,condition in
            guard current(),source.current() else { throw G.Fault.forbidden }
            let reply = try BearyDAVWire.request(initial,ticket,data == nil ? "GET":"PUT",path,body:data,condition:condition,pin:source)
            return .init(status:reply.status,bytes:reply.data,tag:data == nil ? try reply.strong():"")
        }
        let remote = try graph.read { tip,ordinal,hash,load in
            guard current(),source.current() else { throw G.Fault.forbidden }
            if c.readTip != tip || c.readClear != cut {
                c.readTip = tip;c.readClear = cut;c.readPages = [:];c.readCursor = 0
            }
            if ordinal < (c.readCursor ?? 0),let cached = c.readPages?[hash],BearyWebDAV.hash(cached) == hash { return cached }
            let bytes = try load()
            if (c.readPages?.values.reduce(0,{ $0 + $1.count }) ?? 0) + bytes.count <= 16<<20 {
                c.readPages?[hash] = bytes
            }
            c.readCursor = ordinal+1
            if (ordinal+1)%16 == 0 { try c.save(add:false,owner:ticket,source:source) }
            return bytes
        }
        c.readTip = nil;c.readPages = nil;c.readCursor = nil;c.readClear = nil
        let local:Local
        local = try capture(c)
        let inputs = try G.stamps(local.rows)
        guard current(),source.current() else { throw G.Fault.forbidden }
        // Reject either peer's unsupported date transition before replaying a
        // pending head or creating any new durable journal for this round.
        try G.requireInstallableTransition(from:local.rows,to:remote.rows)
        try G.requireInstallableTransition(from:remote.rows,to:local.rows)
        if let pinned = c.roundTip, pinned != remote.tip {
            var tip = remote.tip,rev = remote.revision
            for _ in 0..<256 {
                if tip == pinned { break }
                let d = try JSONDecoder().decode(G.Descriptor.self,from:graph.open(graph.get(tip).bytes,"descriptor",graph.library,rev))
                guard let parent = d.parent else { throw G.Fault.competing }
                tip = parent
                if tip != pinned { guard let prior = d.parentRevision else { throw G.Fault.competing };rev = prior }
            }
            guard tip == pinned else { throw G.Fault.competing }
        }
        // The destructive installation checks also have deterministic
        // rejection cases. Check them while the library is still readable,
        // then leave the existing writer's exact receipt checks in place.
        func requireLocalPlan(_ desired:G.Inventory) throws {
            try G.requireInstallableTransition(from:local.rows,to:desired)
            let blocked = local.protected.intersection((desired["entry",default:[]]+desired["trash",default:[]]).map(\.id))
            guard blocked.isEmpty,current(),source.current() else { throw G.Fault.forbidden }
            let base = c.roundBase ?? [:]
            for marker in desired["withdrawal",default:[]] where !local.protected.contains(marker.id) {
                for kind in ["entry","trash"] {
                    let key = kind+"/"+marker.id
                    if let present = inputs[key],base[key] != present { throw G.Fault.competing }
                }
            }
            let purgeIDs = Set(desired["purge",default:[]].map(\.id))
            if !purgeIDs.isEmpty {
                guard purgeIDs.isDisjoint(with:local.protected),
                      let retained = BearyTombstonePropagation.nonRevocableReplicaIds(accountId:account,entryIds:purgeIDs),
                      retained.isEmpty else { throw G.Fault.forbidden }
                for id in purgeIDs {
                    guard let documents = BearyDiaryAttachmentStore.completeExportAttachments(entryId:id,accountId:account) else { throw G.Fault.incomplete }
                    if inputs["entry/"+id] != nil || inputs["trash/"+id] != nil || !documents.isEmpty {
                        guard base["entry/"+id] != nil || base["trash/"+id] != nil else { throw G.Fault.competing }
                    }
                }
            }
            guard current(),source.current() else { throw G.Fault.forbidden }
        }
        func bindDeletes(_ desired:G.Inventory) throws -> [String:BearyTombstoneStore.DAVDelete] {
            var handles = [String:BearyTombstoneStore.DAVDelete]()
            let live = Set(desired["entry",default:[]].map(\.id))
            let restores = local.rows["trash",default:[]].filter { live.contains($0.id) }
            if restores.isEmpty { return handles }
            guard BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account,{
                guard current(),source.current() else { return false }
                for old in restores {
                    guard c.roundBase?["trash/"+old.id] == inputs["trash/"+old.id],
                          let marker = BearyTombstoneStore.captureDAVDelete(account:account,id:old.id,revision:source.tombstones) else { return false }
                    handles[old.id] = marker
                }
                return current() && source.current()
            }) else { throw G.Fault.competing }
            return handles
        }
        let confirmed:G.Snapshot
        // An authenticated descendant of the pinned parent can invalidate a
        // pending CAS. Recompute from the unchanged local source, never overwrite.
        if let pending = c.roundJournal,remote.tip != pending.parent,
           try graph.get("head").bytes != pending.head {
            guard pending.route == route,pending.clear == cut,pending.inputs == inputs,
                  remote.parent == pending.parent || c.roundTip == remote.tip else { throw G.Fault.competing }
            c.roundJournal = nil
            try c.save(add:false,owner:ticket,source:source)
        }
        if let pending = c.roundJournal {
            try pending.requireOwner(route,cut,inputs)
            let alreadyPublished = try graph.get("head").bytes == pending.head
            if !alreadyPublished {
                try BearyDAVWire.verifyWrites(initial, ticket, pin: source, current: current)
                try graph.requireHead(remote)
            }
            confirmed = try graph.replay(pending, allowWrite: !alreadyPublished) { cursor in
                c.roundJournal?.cursor = cursor;try c.save(add:false,owner:ticket,source:source)
            }
        } else {
            let merged = try G.merge(local.rows,remote.rows,base:c.roundBase ?? [:])
            try requireLocalPlan(merged)
            try G.requireInstallableTransition(from:remote.rows,to:merged)
            c.pendingDeletes = try bindDeletes(merged)
            if merged == remote.rows { confirmed = remote }
            else {
                // A failed capability check must not strand a new durable journal.
                try BearyDAVWire.verifyWrites(initial, ticket, pin: source, current: current)
                try graph.requireHead(remote)
                let pending = try graph.prepare(base:remote,route:route,clear:cut,inputs:inputs) { spool,revision in
                    try self.fill(merged,from:local,graph:spool,revision:revision)
                }
                c.roundJournal = pending;try c.save(add:false,owner:ticket,source:source)
                confirmed = try graph.replay(pending) { cursor in
                    c.roundJournal?.cursor = cursor;try c.save(add:false,owner:ticket,source:source)
                }
            }
        }
        let rows = confirmed.rows
        // Also cover authenticated journal replay; no local cut or stage may
        // be created from an impossible single-day installation.
        try requireLocalPlan(rows)
        let operation = c.staged?.operation ?? UUID()
        let temp = DAVClearPlan.stage(root,operation)
        let staged = C.Stage(operation:operation,binding:ownerBinding,hashes:rows["media",default:[]].map { $0.id }.sorted())
        let reservation = try DAVStageOwner.reserve(root,config:c,identity:storage,stage:staged,valid:current)
        if let prior = c.staged {
            guard prior == staged,current() else { throw G.Fault.competing }
        } else {
            c.staged = staged
            try c.save(add:false,owner:ticket,source:source)
        }
        guard current(),try DAVStageOwner.read(root,key:c.key) == reservation else { throw G.Fault.forbidden }
        if try DAVClearPlan.inode(temp,directory:true) == nil {
            try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.protectionKey:FileProtectionType.complete])
        }
        var pinnedClaim = try reservation.pin(root,key:c.key,valid:current)
        let permitted = Set(staged.hashes).union(pinnedClaim.partial.map { [$0.name] } ?? [])
        guard try Set(FileManager.default.contentsOfDirectory(atPath:temp.path)).isSubset(of:permitted) else { throw G.Fault.competing }
        let incoming = rows["media",default:[]]
        let unfinished = pinnedClaim.partial?.hash
        for row in incoming.filter({$0.id == unfinished}) + incoming.filter({$0.id != unfinished}) {
            let descriptor = try row.value(G.Media.self)
            try pinnedClaim.receive(root,key:c.key,hash:row.id,size:descriptor.size,valid:current) { consume in
                try graph.verify(row,confirmed.revision,consume)
            }
        }
        try graph.requireHead(confirmed)
        guard source.current(),current() else { throw G.Fault.competing }
        let ids = Set(["entry","trash","purge","withdrawal"].flatMap { rows[$0,default:[]].map(\.id) })
        guard ids.allSatisfy(BearyDiaryAttachmentStore.isValidSyncId) else { throw G.Fault.forbidden }
        let plan:C.InstallPlan
        if let pending = c.davInstall {
            guard pending.account == account,pending.route == route,pending.clear == cut,pending.tip == confirmed.tip,
                  try G.stamps(rows) == pending.after,try G.stamps(pending.before) == pending.image else { throw G.Fault.competing }
            plan = pending
        } else {
            guard c.installTip == nil,let deleted = BearyDiaryAttachmentStore.completeExportTombstones() else { throw G.Fault.competing }
            var documents = [String:[BearyDiaryAttachment]]()
            for id in ids where !local.protected.contains(id) {
                guard let saved = BearyDiaryAttachmentStore.completeExportAttachments(entryId:id,accountId:account) else { throw G.Fault.incomplete }
                documents[id] = saved
            }
            guard try G.stamps(capture(c).rows) == inputs,source.current() else { throw G.Fault.competing }
            let handles = c.pendingDeletes ?? [:]
            let plannedLive = Set(rows["entry",default:[]].map(\.id))
            let restores = Set(local.rows["trash",default:[]].map(\.id)).intersection(plannedLive)
            guard Set(handles.keys) == restores else { throw G.Fault.competing }
            plan = C.InstallPlan(account:account,route:route,clear:cut,tip:confirmed.tip,before:local.rows,
                image:inputs,retaining:local.protected,after:try G.stamps(rows),documents:documents,attachmentDeletes:deleted,restoreHandles:handles,
                localBookScope:try bookScope(c,local))
            c.davInstall = plan;c.pendingDeletes = nil
        }
        c.roundJournal = nil;c.installTip = confirmed.tip;c.installClear = cut
        c.incomingIDs = Set((rows["entry",default:[]]+rows["trash",default:[]]+rows["purge",default:[]]).map(\.id))
        let audit = G(library:graph.library,key:graph.key) { path,body,condition in
            guard current(),source.current(),body == nil,condition == nil else { throw G.Fault.forbidden }
            let reply = try BearyDAVWire.request(initial,ticket,"GET",path,pin:source)
            return .init(status:reply.status,bytes:reply.data,tag:try reply.strong())
        }
        let verified = try audit.read()
        guard verified.tip == confirmed.tip,verified.tag == confirmed.tag,verified.rows == rows,source.current() else { throw G.Fault.competing }
        let publication = DAVPublicationCut(binding:ownerBinding,operation:operation,tip:confirmed.tip,digest:BearyWebDAV.hash(try G.encode(rows)))
        c.publication = publication;c.localTarget = rows
        try BearyPaths.restoreAdmission.withDAVPublication {
            guard current(),source.current(),try G.stamps(capture(initial).rows) == inputs else { throw G.Fault.competing }
            try requireLocalPlan(rows)
            try c.save(add:false,owner:ticket,source:source)
            try publishLocal(rows,local,plan,publication)
        }
        // Only the audited remote head followed by a finished local publication
        // can supply an authorization receipt. Local repair returns nil above.
        return c.sequence
    }
}

extension BearyDAVTransport {
    private func install(_ rows:G.Inventory,days:DAVDayWriter,files:[String:URL],local:Local,base:[String:String],plan:C.InstallPlan,restores:[String:DAVRestoreJournal],cleanup:BearyTombstonePropagation.CleanupAdmission?,current:@escaping () -> Bool,persist:(BearyPurgeSyncRecord) -> Bool,terminal:@escaping (BearyPurgeSyncRecord) -> Bool) throws {
        let marks = try rows["bookmark",default:[]].map { try $0.value(BearyBookmarkSyncRecord.self) }
        let purges = try rows["purge",default:[]].map { try $0.value(BearyPurgeSyncRecord.self) }
        let docs = try rows["attachment",default:[]].map { try $0.value(BearyAttachmentSyncRecord.self) }
        let entries = try rows["entry",default:[]].map { row -> Entry in
            var e = try row.value(Entry.self);e.authorId = account;return e
        }
        let trash = try rows["trash",default:[]].map { row -> TrashItem in
            var t = try row.value(TrashItem.self);t.entrySnapshot?.authorId = account;return t
        }
        let grouped = BearyEntrySyncStore.groupByDay(entries)
        guard grouped.skippedCount == 0,docs.allSatisfy(BearyDiaryAttachmentStore.isValidSyncRecord) else { throw G.Fault.incomplete }
        var books = try G.books(rows)
        for h in books.books.compactMap(\.coverHash) {
            guard let file = files[h],file.isFileURL else { throw G.Fault.incomplete }
            let handle = try FileHandle(forReadingFrom:file);defer { try? handle.close() }
            guard let data = try handle.read(upToCount:(8<<20)+1),data.count <= 8<<20,BearyWebDAV.hash(data) == h else { throw G.Fault.incomplete }
            books.coverDataByHash[h] = data
        }
        func plannedEntry(_ id:String) throws -> Entry? {
            guard let row = plan.before["entry"]?.first(where:{ $0.id == id }) else { return nil }
            var e = try row.value(Entry.self);e.authorId = account
            if account == SessionManager.localAccountId,
               let actual = BearyEntrySyncStore.strictSyncOwners(accountId:account)?.first(where:{$0.id == id}),
               BearyWebDAV.owns(actual.authorId,account:account) { e.authorId = actual.authorId }
            return e
        }
        func plannedTrash(_ id:String) throws -> TrashItem? {
            guard let row = plan.before["trash"]?.first(where:{ $0.id == id }) else { return nil }
            var t = try row.value(TrashItem.self);t.entrySnapshot?.authorId = account
            if account == SessionManager.localAccountId,
               let actual = BearyTrashSyncStore.completeExportItems(accountId:account)?.first(where:{$0.id == id}),
               let snapshot = actual.entrySnapshot,BearyWebDAV.owns(snapshot.authorId,account:account) {
                t.entrySnapshot?.authorId = snapshot.authorId
            }
            return t
        }
        func compatible(_ id:String,terminal:Bool = false) -> Bool {
            guard current(),let live = BearyEntrySyncStore.strictSyncOwners(accountId:account)?.filter({ $0.id == id }),
                  let bin = BearyTrashSyncStore.completeExportItems(accountId:account)?.filter({ $0.id == id }),live.count <= 1,bin.count <= 1 else { return false }
            do {
                if var e = live.first {
                    guard BearyWebDAV.owns(e.authorId,account:account),e.isContentExposable,!e.isDeviceOnly,e.isLocked != true else { return false }
                    e.authorId = nil
                    let hash = try G.fingerprint(G.Row(id,e,G.references(e)))
                    guard hash == plan.image["entry/"+id] || (!terminal && hash == plan.after["entry/"+id]) else { return false }
                } else if plan.image["entry/"+id] != nil && !terminal && plan.after["entry/"+id] != nil { return false }
                if var t = bin.first {
                    guard t.isContentExposable,t.isSyncable,let snapshot = t.entrySnapshot,BearyWebDAV.owns(snapshot.authorId,account:account) else { return false }
                    t.entrySnapshot?.authorId = nil
                    let refs = Set(t.imageKeys ?? []).union(t.entrySnapshot.map(G.references) ?? [])
                    let hash = try G.fingerprint(G.Row(id,t,Array(refs)))
                    guard hash == plan.image["trash/"+id] || (!terminal && hash == plan.after["trash/"+id]) else { return false }
                } else if plan.image["trash/"+id] != nil && !terminal && plan.after["trash/"+id] != nil { return false }
                return current()
            } catch { return false }
        }
        func write(_ body:() -> Bool) throws {
            guard current(),BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account,{
                current() && BearyLocalClearDurableState.withLocalMutation(owner.mutation,{ current() && body() && current() }) == true
            }) else { throw G.Fault.forbidden }
        }
        try write { BearyEntrySyncStore.recoverDAVDay(days,authorized:current) }
        func admit(_ commit:() -> Bool) -> Bool {
            guard current(),let pin = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
            return owner.commit(pin,install:commit)
        }
        func restore(_ entry:Entry,_ old:TrashItem,_ journal:DAVRestoreJournal) throws {
            guard let id = entry.id,base["trash/"+id] == plan.image["trash/"+id],
                  old.entrySnapshot?.createdAt == entry.createdAt,plan.image["entry/"+id] == nil else { throw G.Fault.competing }
            try write {
                guard current(),let life = self.lifecycle,let source = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                let proof = BearyEntrySyncStore.DAVRestore(marker:journal.binding.marker,expected:old,source:source,journal:journal) { [self] publish in
                    guard current(),owner.current() else { return false }
                    return BearySyncRouter.withRefetchEpochs(lan:owner.lan,cloud:owner.cloud) {
                        life.tryPerformIfActive { publish() } ?? false
                    }
                }
                return BearyEntrySyncStore.restoreDAV(entry,days:days,proof:proof,authorized:current)
            }
        }
        // Finish a torn marker pair before invoking any generic strict-table reader.
        let interrupted = Set(restores.compactMap { $0.value.phase == nil ? nil : $0.key })
        for var entry in entries {
            guard let id = entry.id,interrupted.contains(id) else { continue }
            guard let old = try plannedTrash(id),let journal = restores[id] else { throw G.Fault.incomplete }
            if account == SessionManager.localAccountId, let snapshot = old.entrySnapshot { entry.authorId = snapshot.authorId }
            try restore(entry,old,journal)
        }
        // R23 left no authenticated mapping for historical day scratch.
        // Its presence can only veto terminal success, never authorize unlink.
        if !purges.isEmpty {
            guard let archive = BearyEntrySyncStore.accountDir(accountId:account),
                  try !FileManager.default.contentsOfDirectory(atPath:archive.path).contains(where:{ $0.hasPrefix(".dav-day-") }) else { throw G.Fault.competing }
        }
        let present = try G.stamps(local.rows)
        let denied = local.protected
        for marker in rows["withdrawal",default:[]] where !denied.contains(marker.id) {
            let id = marker.id
            for kind in ["entry","trash"] {
                let k = kind+"/"+id
                if let existing = present[k] {
                    guard base[k] == existing else { throw G.Fault.competing }
                    if kind == "entry" {
                        guard let prior = try plannedEntry(id) else { throw G.Fault.competing }
                        var hidden = prior;hidden.deviceOnly = true;hidden.archived = 1
                        try write { BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:prior,next:hidden,authorized:current) }
                    } else {
                        guard let prior = try plannedTrash(id) else { throw G.Fault.competing }
                        var hidden = prior;hidden.isDeviceOnly = true;hidden.isVaulted = true
                        hidden.entrySnapshot?.deviceOnly = true;hidden.entrySnapshot?.archived = 1
                        try write { BearyTrashSyncStore.compareDAVTrash(account:account,id:id,prior:prior,next:hidden,authorized:current) }
                    }
                }
            }
        }
        for p in purges {
            let id = p.entryId,prior = try plannedEntry(p.entryId),oldTrash = try plannedTrash(p.entryId)
            guard let cleanup,cleanup.valid(account) else { throw G.Fault.forbidden }
            func allowed() -> Bool { current() && cleanup.valid(account) }
            func qualified() -> Bool { allowed() && terminal(p) }
            try write {
                guard let retained = BearyTombstonePropagation.nonRevocableReplicaIds(accountId:account,entryIds:[id]),
                      !denied.contains(id),!retained.contains(id),compatible(id,terminal:true),
                      let expected = plan.documents[id],
                      let actual = BearyDiaryAttachmentStore.completeExportAttachments(entryId:id,accountId:account),
                      actual == expected || (actual.isEmpty && qualified()) else { return false }
                // An unrelated library's marker cannot destroy an unacknowledged local incarnation.
                if prior != nil || oldTrash != nil || !actual.isEmpty {
                    guard base["entry/"+id] != nil || base["trash/"+id] != nil else { return false }
                }
                guard BearyTombstoneStore.verifyDAVBarrier(p,account:account,retaining:retained.union(denied),authorized:allowed),
                      persist(p),qualified(),compatible(id,terminal:true) else { return false }
                guard BearyDiaryAttachmentStore.deleteEntryAttachmentsForVerifiedPurge(entryId:id,accountId:account,mayRemove:{
                    qualified() && BearyDiaryAttachmentStore.completeExportAttachments(entryId:id,accountId:account) == actual
                }),qualified(),compatible(id,terminal:true),
                      BearyDiaryAttachmentStore.completeExportAttachments(entryId:id,accountId:account)?.isEmpty == true else { return false }
                guard BearyTrashSyncStore.compareDAVTrash(account:account,id:id,prior:oldTrash,next:nil,authorized:{ qualified() }),
                      BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:prior,next:nil,authorized:{ qualified() }),
                      qualified(),let remaining = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                      !remaining.contains(where:{ $0.id == id }),let bin = BearyTrashSyncStore.completeExportItems(accountId:account),
                      !bin.contains(where:{ $0.id == id }) else { return false }
                return qualified()
            }
        }
        let media = Set((rows["entry",default:[]]+rows["trash",default:[]]).flatMap(\.dependencies))
        for h in media {
            guard let file = files[h] else { throw G.Fault.incomplete }
            guard BearyCloudKitSync.installDAVMedia(from:file,hash:h,admit:admit) else { throw G.Fault.incomplete }
            guard let url = BearyCloudKitSync.localMediaFileURL(forKey:h),BearyCloudKitSync.verifyMediaFile(at:url,expectedHash:h) else { throw G.Fault.incomplete }
        }
        for record in docs where record.deleted == 0 && BearyDiaryAttachmentStore.isOverflowRecord(record) {
            guard let file = files[record.contentHash],BearyCloudKitSync.installDAVMedia(from:file,hash:record.contentHash,admit:admit) else { throw G.Fault.incomplete }
        }
        for (id,records) in Dictionary(grouping:docs,by:{ $0.entryId }) {
            guard let expected = plan.documents[id] else { throw G.Fault.forbidden }
            try write {
                compatible(id) && BearyDiaryAttachmentStore.commitDAVDocuments(account:account,id:id,prior:expected,
                    priorDeletes:plan.attachmentDeletes,records:records,files:files,authorized:{ compatible(id) })
            }
        }
        for var item in trash {
            let id = item.id,prior = try plannedEntry(item.id),old = try plannedTrash(item.id)
            if account == SessionManager.localAccountId {
                if let snapshot = old?.entrySnapshot { item.entrySnapshot?.authorId = snapshot.authorId }
                else if let prior { item.entrySnapshot?.authorId = prior.authorId }
            }
            try write {
                guard compatible(id),let source = BearyEntrySyncStore.RowSnapshot.capture(),
                      let table = BearyTombstoneStore.strictBackupVoiceTombstones(accountId:account),
                      table[id] == nil || table[id] == .delete,source.current(),
                      BearyTrashSyncStore.compareDAVTrash(account:account,id:id,prior:old,next:item,authorized:current) else { return false }
                if old == nil {
                    guard BearyTrashSyncStore.confirmDAVDelete(item,account:account,revision:source.tombstones,authorized:current) else { return false }
                }
                guard prior != nil else { return true }
                return BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:prior,next:nil,authorized:{
                    guard current(),let read = BearyTrashSyncStore.completeExportItems(accountId:self.account),
                          let match = read.first(where:{ $0.id == id }) else { return false }
                    do { return try G.encode(match) == G.encode(item) } catch { return false }
                })
            }
        }
        for var entry in entries {
            guard let id = entry.id else { throw G.Fault.incomplete }
            let prior = try plannedEntry(id),old = try plannedTrash(id)
            if account == SessionManager.localAccountId {
                if let prior { entry.authorId = prior.authorId }
                else if let snapshot = old?.entrySnapshot { entry.authorId = snapshot.authorId }
            }
            if let old {
                guard let journal = restores[id] else { throw G.Fault.forbidden }
                if !interrupted.contains(id) { try restore(entry,old,journal) }
            } else {
                try write {
                    compatible(id) && current() && BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:prior,next:entry,authorized:current)
                }
            }
        }
        if !books.books.isEmpty || !books.assignments.isEmpty {
            let prior = try G.books(plan.before)
            guard current(),BearyLocalClearDurableState.withLocalMutation(owner.mutation,{
                BearyBookSync.shared.davInstall(books,prior:prior,account:account,authorized:current)
            }) == true else { throw G.Fault.competing }
        }
        if !marks.isEmpty {
            let prior = try plan.before["bookmark",default:[]].map { try $0.value(BearyBookmarkSyncRecord.self) }
            try write { BearyBookmarkSyncStore.compareDAVBookmarks(marks,prior:prior,account:account,authorized:current) }
        }
    }
}

// One protected redo record per restore. The enclosing encrypted install plan
// owns the preimage and the authenticated generation owns the destination.
final class DAVRestoreJournal {
    enum Phase:Int,Codable,CaseIterable {
        case prepared, day, trash, primary, backup, done
    }
    struct Binding:Codable,Equatable {
        let marker:BearyTombstoneStore.DAVDelete
        let owner:String
        let clear:Int
        let route:UUID
        let tip:String
        let trash:String
        let target:String
    }
    private struct State:Codable,Equatable {
        let binding:Binding
        let phase:Phase
        let count:Int
    }
    let binding:Binding
    let url:URL
    private let key:SymmetricKey
    private let aad:Data
    private var state:State?
    var phase:Phase? { state?.phase }
    var beforeCount:Int? { state?.count }
    #if DEBUG
    enum Cut:CaseIterable { case intent, dayRename, completionWrite, dayReceipt, trashRename, trashReceipt, primaryWrite, primaryReceipt, backupWrite, backupReceipt, tokenWrite, doneReceipt }
    var stop:((Cut) -> Bool)?
    #endif
    init(root:URL,binding:Binding,secret:Data) throws {
        guard root.isFileURL,secret.count == 32 else { throw DAVGeneration.Fault.forbidden }
        self.binding = binding
        aad = try DAVGeneration.encode(binding)
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial:SymmetricKey(data:secret),salt:Data(binding.route.uuidString.utf8),
            info:Data("Beary.DAV.restore.v18".utf8),outputByteCount:32)
        url = root.appendingPathComponent("dav-restore-"+binding.marker.token.uuidString)
        do { state = try read() }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { state = nil }
    }
    private func read() throws -> State {
        let bytes = try Data(contentsOf:url) // local-first: allow protected local DAV transaction only
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:key,authenticating:aad)
        let decoded = try JSONDecoder().decode(State.self,from:plain)
        guard decoded.binding == binding,decoded.count >= 0 else { throw DAVGeneration.Fault.forbidden }
        return decoded
    }
    func resetAfterCompensation(authorized:() -> Bool) -> Bool {
        guard phase == .prepared || phase == .day || phase == .trash else { return false }
        return store(.prepared,count:nil,compensating:true,authorized:authorized)
    }
    func advance(_ next:Phase,count:Int? = nil,authorized:() -> Bool) -> Bool {
        store(next,count:count,compensating:false,authorized:authorized)
    }
    private func store(_ next:Phase,count:Int?,compensating:Bool,authorized:() -> Bool) -> Bool {
        guard authorized() else { return false }
        do {
            if let previous = state {
                guard try read() == previous else { return false }
                if !compensating {
                    if previous.phase.rawValue >= next.rawValue { return true }
                    guard previous.phase.rawValue+1 == next.rawValue else { return false }
                }
            } else if next != .prepared { return false }
            guard let n = state?.count ?? count,n >= 0 else { return false }
            let payload = State(binding:binding,phase:next,count:n)
            guard let bytes = try AES.GCM.seal(DAVGeneration.encode(payload),using:key,authenticating:aad).combined else { return false }
            let dir = url.deletingLastPathComponent(),tmp = dir.appendingPathComponent(".dav-restore-"+UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:tmp) }
            try bytes.write(to:tmp,options:[.withoutOverwriting,.completeFileProtection])
            let file = try FileHandle(forWritingTo:tmp);defer { try? file.close() }
            try file.synchronize()
            guard authorized() else { return false }
            if state == nil {
                guard Darwin.link(tmp.path,url.path) == 0 else { return false }
            } else { guard Darwin.rename(tmp.path,url.path) == 0 else { return false } }
            let fd = Darwin.open(dir.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { return false };defer { Darwin.close(fd) }
            guard Darwin.fsync(fd) == 0,try read() == payload,authorized() else { return false }
            state = payload
            #if DEBUG
            let cuts:[Cut] = [.intent,.dayReceipt,.trashReceipt,.primaryReceipt,.backupReceipt,.doneReceipt]
            if stop?(cuts[next.rawValue]) == true { return false }
            #endif
            return true
        } catch { return false }
    }
    static func fingerprints(_ old:TrashItem,_ entry:Entry) throws -> (String,String) {
        guard let id = entry.id,id == old.id else { throw DAVGeneration.Fault.forbidden }
        var t = old,e = entry;t.entrySnapshot?.authorId = nil;e.authorId = nil
        let deps = Set(t.imageKeys ?? []).union(t.entrySnapshot.map(DAVGeneration.references) ?? [])
        return try (DAVGeneration.fingerprint(.init(id,t,Array(deps))),DAVGeneration.fingerprint(.init(id,e,DAVGeneration.references(e))))
    }
    func matches(_ old:TrashItem,_ entry:Entry) -> Bool {
        guard let pair = try? Self.fingerprints(old,entry) else { return false }
        return pair.0 == binding.trash && pair.1 == binding.target
    }
    static func syncFile(_ url:URL) -> Bool {
        let file = Darwin.open(url.path,O_RDONLY | O_NOFOLLOW)
        guard file >= 0 else { return false };defer { Darwin.close(file) }
        let dir = Darwin.open(url.deletingLastPathComponent().path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { return false };defer { Darwin.close(dir) }
        return Darwin.fsync(file) == 0 && Darwin.fsync(dir) == 0
    }
    func retire() {
        guard let state,state.phase == .done,(try? read()) == state else { return }
        try? FileManager.default.removeItem(at:url)
    }
}


// The durable identity never incorporates process-local authorization counters.
struct DAVStorageIdentity:Codable,Equatable {
    let account:Int
    let route:UUID
    let store:UUID
    let cut:UUID
    let directory:UInt64
    let destination:String
    var binding:String { get throws { "v20-"+BearyWebDAV.hash(try DAVGeneration.encode(self)) } }
    var generation:Int { get throws {
        let digest = SHA256.hash(data:try DAVGeneration.encode(self))
        return digest.prefix(7).reduce(0) { ($0 << 8) | Int($1) }
    } }
    static func file(_ root:URL) -> URL { root.appendingPathComponent(".dav-storage-v2") }
    static func identity(_ root:URL,account:Int,route:UUID,destination:String,create:Bool) throws -> Self {
        var node = stat()
        guard root.isFileURL,(account > 0 || account == SessionManager.localAccountId),Darwin.lstat(root.path,&node) == 0,node.st_mode & S_IFMT == S_IFDIR else { throw DAVGeneration.Fault.forbidden }
        let url = file(root)
        if create && !FileManager.default.fileExists(atPath:url.path) {
            try DAVGeneration.encode([UUID(),UUID()]).write(to:url,options:[.completeFileProtection,.withoutOverwriting])
            guard DAVRestoreJournal.syncFile(url) else { throw DAVGeneration.Fault.incomplete }
        }
        let bytes = try Data(contentsOf:url) // local-first: allow local store identity only
        let pair = try JSONDecoder().decode([UUID].self,from:bytes)
        guard pair.count == 2 else { throw DAVGeneration.Fault.forbidden }
        let archive = root.appendingPathComponent(BearyEntrySyncStore.directoryPrefix+"_"+String(BearyEntrySyncStore.localBucketAccountId))
        var dir = stat()
        guard Darwin.lstat(archive.path,&dir) == 0,dir.st_mode & S_IFMT == S_IFDIR else { throw DAVGeneration.Fault.forbidden }
        return Self(account:account,route:route,store:pair[0],cut:pair[1],directory:UInt64(dir.st_ino),destination:destination)
    }
    static let revocationKey = "Beary.DAV.storageRevocation.v2"
    static func revokeIfPresent() {
        guard let root = BearyPaths.appSupport else { return }
        var node = stat()
        if Darwin.lstat(file(root).path,&node) != 0 && errno == ENOENT { return }
        UserDefaults.standard.set(UUID().uuidString,forKey:revocationKey)
        _ = UserDefaults.standard.synchronize()
        _ = retire(root)
    }
    static func retire(_ root:URL) -> Bool {
        let url = file(root)
        var info = stat()
        if Darwin.lstat(url.path,&info) != 0 { return errno == ENOENT }
        do {
            let bytes = try DAVGeneration.encode([UUID(),UUID()])
            try bytes.write(to:url,options:[.atomic,.completeFileProtection])
            return DAVRestoreJournal.syncFile(url) && (try? Data(contentsOf:url)) == bytes // local-first: allow local revocation readback
        } catch { return false }
    }
}

struct DAVPublicationCut:Codable,Equatable {
    let binding:String
    let operation:UUID
    let tip:String
    let digest:String
    static func url(_ root:URL) -> URL { root.appendingPathComponent(".dav-publication-v2") }
    func check(_ root:URL,key:Data) throws -> Bool {
        let file = Self.url(root)
        var info = stat()
        guard Darwin.lstat(file.path,&info) == 0 else {
            if errno == ENOENT { return false };throw DAVGeneration.Fault.forbidden
        }
        guard info.st_mode & S_IFMT == S_IFREG,info.st_size <= 4096 else { throw DAVGeneration.Fault.forbidden }
        let sealed = try Data(contentsOf:file) // local-first: allow protected publication intent
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined:sealed),using:SymmetricKey(data:key),authenticating:Data("Beary.DAV.publication.v20".utf8))
        guard try JSONDecoder().decode(Self.self,from:plain) == self else { throw DAVGeneration.Fault.competing }
        return true
    }
    func begin(_ root:URL,key:Data) throws {
        if try check(root,key:key) { return }
        guard let data = try AES.GCM.seal(DAVGeneration.encode(self),using:SymmetricKey(data:key),authenticating:Data("Beary.DAV.publication.v20".utf8)).combined else { throw DAVGeneration.Fault.incomplete }
        let tmp = root.appendingPathComponent(UUID().uuidString),target = Self.url(root)
        defer { try? FileManager.default.removeItem(at:tmp) }
        try data.write(to:tmp,options:[.withoutOverwriting,.completeFileProtection])
        guard DAVRestoreJournal.syncFile(tmp),Darwin.link(tmp.path,target.path) == 0,DAVRestoreJournal.syncFile(target),try check(root,key:key) else { throw DAVGeneration.Fault.incomplete }
    }
    func finish(_ root:URL,key:Data) throws {
        guard try check(root,key:key) else { return }
        let fd = Darwin.open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw DAVGeneration.Fault.incomplete };defer { Darwin.close(fd) }
        guard Darwin.unlinkat(fd,Self.url(root).lastPathComponent,0) == 0,Darwin.fsync(fd) == 0 else { throw DAVGeneration.Fault.incomplete }
    }
}
// Local dispatch consumes a blocked kick. Never fall through to ordinary sync.
enum DAVLocalDispatch {
    enum Trigger:Equatable { case launch,manual,kick,reauthorize }
    static let released = Notification.Name("beary.dav.localPublicationReleased")
    static let queue = DispatchQueue(label:"beary.dav.local-recovery",qos:.userInitiated)
    static func present(_ file:URL) -> Bool {
        var info = stat()
        return Darwin.lstat(file.path,&info) == 0 || errno != ENOENT
    }
    static func suspended(_ root:URL) -> URL { root.appendingPathComponent(".dav-suspended-v1") }
    static func suspend(_ root:URL) {
        guard present(DAVPublicationCut.url(root)) else { return }
        let file = suspended(root)
        do {
            let raw = try Data(contentsOf:DAVPublicationCut.url(root)) // local-first: allow protected local intent
            try Data(BearyWebDAV.hash(raw).utf8).write(to:file,options:[.atomic,.completeFileProtection])
            guard DAVRestoreJournal.syncFile(file) else { throw DAVGeneration.Fault.incomplete }
        } catch { if root == BearyPaths.appSupport { DAVStorageIdentity.revokeIfPresent() } }
    }
    static func inspect(_ c:BearyWebDAV.Config,root:URL,identity:DAVStorageIdentity,authorized:() -> Bool) throws -> DAVPublicationCut {
        guard authorized(),c.clearPlan == nil,c.storage == identity,identity.account == c.account,identity.route == c.route,
              let cut = c.publication,cut.binding == c.installBinding,try identity.binding == cut.binding,
              try cut.check(root,key:c.key),authorized() else { throw DAVGeneration.Fault.forbidden }
        if let plan = c.davInstall,let target = c.localTarget {
            guard plan.account == c.account,plan.route == c.route,plan.tip == cut.tip,c.installTip == cut.tip,
                  try identity.generation == plan.clear,plan.clear == c.installClear,
                  try DAVGeneration.stamps(plan.before) == plan.image,try DAVGeneration.stamps(target) == plan.after,
                  try BearyWebDAV.hash(DAVGeneration.encode(target)) == cut.digest else { throw DAVGeneration.Fault.incomplete }
        } else {
            guard c.davInstall == nil,c.localTarget == nil,c.installTip == nil,c.roundTip == cut.tip else { throw DAVGeneration.Fault.incomplete }
        }
        return cut
    }
    #if DEBUG
    struct Fixture {
        let root:URL
        let configuration:BearyWebDAV.Config
        let identity:DAVStorageIdentity
        let authorized:() -> Bool
        let attempted:(Trigger) -> Void
        let commit:(DAVPublicationCut) throws -> Void
    }
    static var synthetic:Fixture?
    #endif
    static func dispatch(_ trigger:Trigger,config:BearyWebDAV.Config,root:URL,identity:DAVStorageIdentity,
                         valid:() -> Bool,commit:(DAVPublicationCut) throws -> Void) throws {
        let cut = try inspect(config,root:root,identity:identity,authorized:valid)
        let pause = suspended(root)
        if present(pause) {
            guard trigger == .reauthorize,valid(),try cut.check(root,key:config.key),
                  let digest = try DAVClearPlan.digest(DAVPublicationCut.url(root)),
                  try DAVClearPlan.digest(pause) == BearyWebDAV.hash(Data(digest.utf8)) else { throw DAVGeneration.Fault.forbidden }
        }
        guard valid() else { throw DAVGeneration.Fault.forbidden }
        try commit(cut)
    }
    @discardableResult static func intercept(_ trigger:Trigger,account:Int? = nil) -> Bool {
        #if DEBUG
        if let f = synthetic {
            f.attempted(trigger)
            do {
                guard account == nil || account == f.configuration.account else { return true }
                try dispatch(trigger,config:f.configuration,root:f.root,identity:f.identity,valid:f.authorized,commit:f.commit)
            } catch { return true }
            return true
        }
        #endif
        guard let root = BearyPaths.appSupport,present(DAVPublicationCut.url(root)) else { return false }
        if !Thread.isMainThread {
            DispatchQueue.main.async { _ = intercept(trigger,account:account) }
            return true
        }
        guard BearyWebDAV.dataAvailable,let id = BearyWebDAV.confirmedAccount(),
              account == nil || account == id,!BearyLocalClearDurableState.hasUnresolved,
              let approval = BearyTombstonePropagation.CleanupAdmission.capture(id,scope:.transport) else { return true }
        queue.async {
            do {
                guard approval.valid(id),BearyWebDAV.dataAvailable,let config = try BearyWebDAV.Config.read(id) else { return }
                let transport = BearyDAVTransport(config)
                let valid = { approval.valid(id) && transport.isAvailable && BearyWebDAV.dataAvailable }
                try dispatch(trigger,config:config,root:root,identity:config.readIdentity(),valid:valid) { _ in
                    try transport.round(config,localOnly:true,resuming:trigger == .reauthorize,approval:valid)
                }
                guard valid(),!present(DAVPublicationCut.url(root)),!BearyPaths.restoreAdmission.blocked else { return }
                DispatchQueue.main.async {
                    guard valid(),!BearyPaths.restoreAdmission.blocked else { return }
                    BearyBroadcast.post(name:released,object:nil,userInfo:["accountId":id])
                }
            } catch { BearyLog.debug(tag:"BearyEntrySync",message:"Local DAV publication remains unavailable") }
        }
        return true
    }
}
// Explicit local deletion is the only caller. The encrypted configuration is
// the redo record, not an authorization to retry after a crash.
struct DAVClearPlan:Codable,Equatable {
    let identity:DAVStorageIdentity
    let operation:UUID?
    let media:[String]
    let journals:[String:String]
    let marker:String?
    let suspension:String?
    let directory:UInt64?
    var clearDomain:DAVStorageIdentity? = nil
    var mediaNodes:[String:UInt64]? = nil
    var partial:DAVStageOwner.Partial? = nil
    var partialDigest:String? = nil
    var day:DAVDayWriter.Intent? = nil
    var dayFile:DAVStageOwner.FileID? = nil
    var dayDigest:String? = nil
    var partialNode:DAVStageOwner.FileID? = nil
    var stagedIDs:[String:DAVStageOwner.FileID]? = nil
    static func stage(_ root:URL,_ operation:UUID) -> URL {
        root.appendingPathComponent(".dav-stage-"+operation.uuidString)
    }
    static func inode(_ url:URL,directory:Bool = false) throws -> UInt64? {
        var st = stat()
        if Darwin.lstat(url.path,&st) != 0 {
            if errno == ENOENT { return nil };throw DAVGeneration.Fault.forbidden
        }
        guard st.st_mode & S_IFMT == (directory ? S_IFDIR:S_IFREG) else { throw DAVGeneration.Fault.forbidden }
        return UInt64(st.st_ino)
    }
    static func digest(_ url:URL) throws -> String? {
        guard let node = try inode(url) else { return nil }
        let fd = Darwin.open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw DAVGeneration.Fault.incomplete }
        let h = FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer { try? h.close() }
        var before = stat(),after = stat()
        guard Darwin.fstat(fd,&before) == 0,before.st_mode & S_IFMT == S_IFREG,UInt64(before.st_ino) == node else { throw DAVGeneration.Fault.competing }
        var hash = SHA256()
        while let bytes = try h.read(upToCount:1<<20),!bytes.isEmpty { hash.update(data:bytes) }
        guard Darwin.fstat(fd,&after) == 0,before.st_size == after.st_size,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              try inode(url) == node else { throw DAVGeneration.Fault.competing }
        return BearyCrypto.hex(hash.finalize())
    }
    static func prepare(_ c:BearyWebDAV.Config,root:URL,identity:DAVStorageIdentity) throws -> Self {
        guard c.account == identity.account,c.storage == identity,c.route == identity.route else { throw DAVGeneration.Fault.forbidden }
        if let pending = try DAVStageOwner.read(root,key:c.key)?.retirement {
            guard pending.identity == identity,pending.operation == c.staged?.operation else { throw DAVGeneration.Fault.competing }
            try pending.walk(root,remove:false,authorized:{true})
            return pending
        }
        let marker = try digest(DAVPublicationCut.url(root)),pause = try digest(DAVLocalDispatch.suspended(root))
        var journals = [String:String](),media = [String](),dir:UInt64?
        if let cut = c.publication {
            guard try identity.binding == cut.binding,cut.binding == c.installBinding else { throw DAVGeneration.Fault.forbidden }
            if marker != nil { guard try cut.check(root,key:c.key) else { throw DAVGeneration.Fault.forbidden } }
            if let pause { guard let marker,pause == BearyWebDAV.hash(Data(marker.utf8)) else { throw DAVGeneration.Fault.forbidden } }
            if let rows = c.localTarget,let plan = c.davInstall {
                guard try BearyWebDAV.hash(DAVGeneration.encode(rows)) == cut.digest,plan.tip == cut.tip,
                      plan.route == c.route,plan.account == c.account,try plan.clear == identity.generation,
                      try DAVGeneration.stamps(rows) == plan.after,try DAVGeneration.stamps(plan.before) == plan.image else { throw DAVGeneration.Fault.incomplete }
                media = rows["media",default:[]].map(\.id)
                for (id,lease) in plan.restoreHandles ?? [:] {
                    guard lease.id == id,lease.account == c.account,let old = plan.image["trash/"+id],let next = plan.after["entry/"+id] else { throw DAVGeneration.Fault.forbidden }
                    let binding = DAVRestoreJournal.Binding(marker:lease,owner:cut.binding,clear:plan.clear,route:c.route,tip:cut.tip,trash:old,target:next)
                    let journal = try DAVRestoreJournal(root:root,binding:binding,secret:c.key)
                    if let hash = try digest(journal.url) { journals[journal.url.lastPathComponent] = hash }
                }
            } else {
                guard c.roundTip == cut.tip,c.localTarget == nil,c.davInstall == nil else { throw DAVGeneration.Fault.incomplete }
                journals = c.retiringJournals ?? [:]
                media = (c.roundBase ?? [:]).keys.filter { $0.hasPrefix("media/") }.map { String($0.dropFirst(6)) }
            }
            dir = try inode(stage(root,cut.operation),directory:true)
        } else if marker != nil || pause != nil { throw DAVGeneration.Fault.forbidden }
        if let stageClaim = c.staged {
            guard try stageClaim.binding == identity.binding,c.publication == nil || c.publication?.operation == stageClaim.operation else { throw DAVGeneration.Fault.forbidden }
            if c.publication != nil && media.sorted() != stageClaim.hashes { throw DAVGeneration.Fault.competing }
            media = stageClaim.hashes;dir = try inode(stage(root,stageClaim.operation),directory:true)
        }
        var plan = Self(identity:identity,operation:c.publication?.operation ?? c.staged?.operation,media:media.sorted(),journals:journals,marker:marker,suspension:pause,directory:dir)
        if let claim = try DAVStageOwner.read(root,key:c.key) {
            guard claim.identity == identity,claim.stage == c.staged || (claim.node == nil && dir == nil && c.staged == nil),
                  claim.node == dir || dir == nil || claim.node == nil else { throw DAVGeneration.Fault.competing }
            if let day = claim.day {
                guard c.publication != nil,claim.partial == nil,dir != nil else { throw DAVGeneration.Fault.forbidden }
                let fd = try claim.openStage(root);defer { Darwin.close(fd) }
                if let item = try DAVStageOwner.FileID.at(fd,day.name) {
                    guard item.1 <= day.length,day.file == item.0 || (day.file == nil && item.1 == 0) else { throw DAVGeneration.Fault.competing }
                    plan.day = day;plan.dayFile = item.0
                    plan.dayDigest = try digest(stage(root,claim.stage.operation).appendingPathComponent(day.name))
                    guard plan.dayDigest != nil else { throw DAVGeneration.Fault.incomplete }
                }
            }
            plan.stagedIDs = claim.completed
            if claim.partial?.file != nil && dir == nil { throw DAVGeneration.Fault.incomplete }
            if let recorded = claim.completed,!recorded.isEmpty && dir == nil { throw DAVGeneration.Fault.incomplete }
            if let partial = claim.partial,dir != nil {
                let fd = try claim.openStage(root);defer { Darwin.close(fd) }
                try claim.validatePartial(fd)
                if let existing = try DAVStageOwner.FileID.at(fd,partial.name) {
                    plan.partial = partial;plan.partialNode = existing.0
                    plan.partialDigest = try digest(stage(root,claim.stage.operation).appendingPathComponent(partial.name))
                    guard plan.partialDigest != nil else { throw DAVGeneration.Fault.incomplete }
                } else if let finished = try DAVStageOwner.FileID.at(fd,partial.hash) {
                    var ids = plan.stagedIDs ?? [:];ids[partial.hash] = finished.0;plan.stagedIDs = ids
                } else if partial.file != nil { throw DAVGeneration.Fault.incomplete }
            }
        }
        if let operation = plan.operation,dir != nil {
            guard media.allSatisfy(BearyCloudKitSync.isContentHash),Set(media).count == media.count else { throw DAVGeneration.Fault.forbidden }
            var captured = [String:UInt64]()
            for hash in media {
                if let node = try inode(stage(root,operation).appendingPathComponent(hash)) { captured[hash] = node }
            }
            if let ids = plan.stagedIDs {
                guard Set(ids.keys) == Set(captured.keys) else { throw DAVGeneration.Fault.competing }
            }
            plan.mediaNodes = captured
        }
        try plan.walk(root,remove:false,authorized:{true})
        return plan
    }
    func walk(_ root:URL,remove:Bool,authorized:() -> Bool) throws {
        func visit(_ url:URL,_ expected:String?) throws {
            guard authorized() else { throw DAVGeneration.Fault.forbidden }
            guard let node = try Self.inode(url) else { return }
            guard let expected,try Self.digest(url) == expected,try Self.inode(url) == node,authorized() else { throw DAVGeneration.Fault.competing }
            if remove {
                guard Darwin.unlink(url.path) == 0,try Self.inode(url) == nil else { throw DAVGeneration.Fault.incomplete }
            }
        }
        if let operation {
            let stage = Self.stage(root,operation)
            if let live = try Self.inode(stage,directory:true) {
                guard live == directory,media.allSatisfy(BearyCloudKitSync.isContentHash),
                      try Set(FileManager.default.contentsOfDirectory(atPath:stage.path)).isSubset(of:Set(media).union(partial.map { [$0.name] } ?? []).union(day.map { [$0.name] } ?? [])) else { throw DAVGeneration.Fault.competing }
                let fd = Darwin.open(stage.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard fd >= 0 else { throw DAVGeneration.Fault.incomplete };defer { Darwin.close(fd) }
                var parent = stat()
                guard Darwin.fstat(fd,&parent) == 0,UInt64(parent.st_ino) == live else { throw DAVGeneration.Fault.competing }
                if let day,let item = try DAVStageOwner.FileID.at(fd,day.name) {
                    guard let expected = dayFile,let digest = dayDigest,item.0 == expected,item.1 <= day.length,authorized(),
                          try Self.digest(stage.appendingPathComponent(day.name)) == digest,
                          try DAVStageOwner.FileID.at(fd,day.name)?.0 == expected,authorized() else { throw DAVGeneration.Fault.competing }
                    if remove && Darwin.unlinkat(fd,day.name,0) != 0 { throw DAVGeneration.Fault.incomplete }
                }
                if let p = partial {
                    guard let expected = partialNode,let digest = partialDigest,media.contains(p.hash),
                          try DAVStageOwner.FileID.at(fd,p.hash) == nil else { throw DAVGeneration.Fault.competing }
                    if let actual = try DAVStageOwner.FileID.at(fd,p.name) {
                        guard actual.0 == expected,actual.1 <= p.limit,authorized(),
                              try Self.digest(stage.appendingPathComponent(p.name)) == digest,
                              try DAVStageOwner.FileID.at(fd,p.name)?.0 == expected,authorized() else { throw DAVGeneration.Fault.competing }
                        if remove && Darwin.unlinkat(fd,p.name,0) != 0 { throw DAVGeneration.Fault.incomplete }
                    }
                }
                for hash in media {
                    guard authorized(),try Self.inode(stage,directory:true) == live else { throw DAVGeneration.Fault.competing }
                    let path = stage.appendingPathComponent(hash)
                    guard let node = try Self.inode(path) else { continue }
                    guard mediaNodes == nil || mediaNodes?[hash] == node else { throw DAVGeneration.Fault.competing }
                    if let expected = stagedIDs?[hash] {
                        guard try DAVStageOwner.FileID.at(fd,hash)?.0 == expected else { throw DAVGeneration.Fault.competing }
                    }
                    var current = stat()
                    guard try Self.digest(path) == hash,authorized(),Darwin.fstatat(fd,hash,&current,AT_SYMLINK_NOFOLLOW) == 0,
                          current.st_mode & S_IFMT == S_IFREG,current.st_nlink == 1,UInt64(current.st_ino) == node else { throw DAVGeneration.Fault.competing }
                    if remove && Darwin.unlinkat(fd,hash,0) != 0 { throw DAVGeneration.Fault.incomplete }
                }
                if remove && Darwin.fsync(fd) != 0 { throw DAVGeneration.Fault.incomplete }
                if remove { guard authorized(),try Self.inode(stage,directory:true) == live,Darwin.rmdir(stage.path) == 0 else { throw DAVGeneration.Fault.incomplete } }
            }
        }
        for (name,hash) in journals {
            guard let token = UUID(uuidString:String(name.dropFirst(12))),name == "dav-restore-"+token.uuidString else { throw DAVGeneration.Fault.forbidden }
            try visit(root.appendingPathComponent(name),hash)
        }
        if remove {
            let fd = Darwin.open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw DAVGeneration.Fault.incomplete };defer { Darwin.close(fd) }
            guard Darwin.fsync(fd) == 0 else { throw DAVGeneration.Fault.incomplete }
        }
        try visit(DAVLocalDispatch.suspended(root),suspension)
        try visit(DAVPublicationCut.url(root),marker)
        if remove {
            let fd = Darwin.open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw DAVGeneration.Fault.incomplete };defer { Darwin.close(fd) }
            guard Darwin.fsync(fd) == 0 else { throw DAVGeneration.Fault.incomplete }
        }
    }
}

struct DAVExplicitClear {
    let account:Int?
    let authorized:() -> Bool
    #if DEBUG
    var fixture:((() -> Int) -> Int)? = nil
    #endif
    static func capture() -> Self {
        let session = SessionManager.shared,id = BearyWebDAV.confirmedAccount(),revision = session.mcpSessionRevision
        let generation = session.currentSessionGeneration,auth = session.currentAuthEpoch
        return Self(account:id,authorized:{
            guard session.currentSessionGeneration == generation,session.currentAuthEpoch == auth,
                  session.mcpSessionRevision == revision,BearyWebDAV.confirmedAccount() == id else { return false }
            guard let id else { return false }
            return BearyWebDAV.dataAvailable && session.confirmsCleanupOwner(id,revision:revision,scope:.local)
        })
    }
    // The same preflight/sweep/commit ordering is used by the actual settings
    // worker and by the isolated failure-injection host.
    static func execute(root:URL,plan:DAVClearPlan,valid:() -> Bool,ordinary:() -> Int,commit:() throws -> Void) throws -> Int {
        guard valid() else { return 1 }
        try plan.walk(root,remove:false,authorized:valid)
        guard valid() else { return 1 }
        let failures = ordinary()
        guard failures == 0,valid() else { return max(1,failures) }
        try plan.walk(root,remove:true,authorized:valid)
        guard valid() else { return 1 }
        try commit()
        return 0
    }
    func perform(_ ordinary:() -> Int) -> Int {
        #if DEBUG
        if let fixture { return fixture(ordinary) }
        #endif
        guard let root = BearyPaths.appSupport,BearyLocalClearDurableState.explicitClearDrained else { return 1 }
        return worker(root:root,enabled:BearyWebDAV.trial,load:BearyWebDAV.Config.read,
                      resolve:{ try $0.readIdentity() },save:{ config in
                          try config.save(add:false,clearAuthorization:authorized)
                      },drained:{ BearyLocalClearDurableState.explicitClearDrained },
                      retire:{ DAVStorageIdentity.revokeIfPresent() },ordinary:ordinary)
    }
    func worker(root:URL,gate:BearyRestoreAdmission = BearyPaths.restoreAdmission,enabled:Bool,load:(Int)throws -> BearyWebDAV.Config?,
                resolve:(BearyWebDAV.Config)throws -> DAVStorageIdentity,
                save:(inout BearyWebDAV.Config)throws -> Void,drained:() -> Bool,
                retire:() -> Void,ordinary:() -> Int) -> Int {
        do {
            guard drained() else { return 1 }
            let lease = try DAVProcessLease(root,"round");defer { withExtendedLifetime(lease) {} }
            let staged = try DAVStageOwner.pending(root)
            let pending = staged || DAVLocalDispatch.present(DAVPublicationCut.url(root)) || DAVLocalDispatch.present(DAVLocalDispatch.suspended(root)) ||
                (account.map { DAVLocalDispatch.present(root.appendingPathComponent("dav-journal-v1-"+String($0))) } ?? false)
            guard pending else { return ordinary() }
            guard enabled,let account,authorized(),var c = try load(account),c.account == account else { return 1 }
            if !staged,c.storage == nil,c.clearPlan == nil,c.publication == nil,c.installTip == nil,c.automatic == false,
               c.roundJournal == nil,c.davInstall == nil,c.localTarget == nil,c.transaction == nil,c.davPending == nil,
               !DAVLocalDispatch.present(DAVPublicationCut.url(root)),authorized() { return ordinary() }
            guard let identity = c.storage,identity.account == account,c.route == identity.route else { return 1 }
            let claim = try DAVStageOwner.inspect(root,config:c,identity:identity)
            let plan:DAVClearPlan
            if let prior = c.clearPlan {
                let pair = try JSONDecoder().decode([UUID].self,from:Data(contentsOf:DAVStorageIdentity.file(root))) // local-first: allow authenticated clear retry identity
                let domain = root.appendingPathComponent(BearyEntrySyncStore.directoryPrefix+"_"+String(BearyEntrySyncStore.localBucketAccountId))
                let remaining = try DAVClearPlan.inode(domain,directory:true)
                let pinned = prior.clearDomain ?? identity
                guard pinned.account == account,pinned.route == c.route,pinned.directory == identity.directory,remaining == nil || remaining == identity.directory,
                      prior.identity == identity,prior.operation == (c.publication?.operation ?? c.staged?.operation),pair == [pinned.store,pinned.cut] else { return 1 }
                plan = prior
            } else {
                let live = try resolve(c)
                if live != identity {
                    guard claim == nil,try DAVStageOwner.legacyClear(c,root:root,original:identity,live:live) else { return 1 }
                }
                guard authorized() else { return 1 }
                var prepared = try DAVClearPlan.prepare(c,root:root,identity:identity)
                prepared.clearDomain = live
                plan = prepared
                c.clearPlan = plan;c.automatic = false
                try save(&c)
            }
            func valid() -> Bool {
                guard authorized(),drained(),let stored = try? load(account) else { return false }
                guard stored == c,stored.clearPlan == plan else { return false }
                guard let entries = try? DAVStageOwner.candidates(root),entries.isEmpty ||
                    (plan.operation.map { entries == [DAVClearPlan.stage(root,$0).lastPathComponent] } ?? false) else { return false }
                if let claim { return (try? DAVStageOwner.read(root,key:c.key)) == claim }
                return !DAVLocalDispatch.present(DAVStageOwner.url(root))
            }
            return try gate.withDAVPublication {
              try Self.execute(root:root,plan:plan,valid:valid,ordinary:ordinary) {
                var reset = BearyWebDAV.Config(account:account,endpoint:c.endpoint,user:c.user,password:c.password,key:c.key,create:false)
                reset.sequence = c.sequence;reset.automatic = false;reset.credentialGeneration = c.credentialGeneration
                try claim?.retire(root,key:c.key,valid:valid)
                guard authorized(),drained(),try load(account) == c,try !DAVStageOwner.pending(root) else { throw DAVGeneration.Fault.competing }
                try save(&reset)
                retire()
              }
            }
        } catch { return 1 }
    }
}
// All changes to this single-bucket index are serialized by the DAV round
// lease. Discovery is deliberately keyless. Only the original configuration
// may authenticate a claim. Names alone never grant deletion authority.
struct DAVStageOwner: Codable, Equatable {
    typealias Config = BearyWebDAV.Config
    let identity:DAVStorageIdentity
    let stage:Config.Stage
    let sequence:UUID
    let node:UInt64?
    var day:DAVDayWriter.Intent? = nil
    var partial:Partial? = nil
    var completed:[String:FileID]? = nil
    var retirement:DAVClearPlan? = nil
    private static let domain = Data("Beary.DAV.stage-owner.v22".utf8)
    static func url(_ root:URL) -> URL { root.appendingPathComponent(".dav-stage-owner-v22") }
    static func candidates(_ root:URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath:root.path).filter {
            $0.hasPrefix(".dav-stage-") && $0 != url(root).lastPathComponent
        }
    }
    static func pending(_ root:URL) throws -> Bool {
        if DAVLocalDispatch.present(url(root)) { return true }
        return try !candidates(root).isEmpty
    }
    static func switchingOwner(_ root:URL) {
        // Called under SessionManager.currentUserLock: no wait, no credential
        // lookup, no callbacks into SessionManager or the publication fence.
        if DAVLocalDispatch.present(DAVPublicationCut.url(root)) { DAVLocalDispatch.suspend(root);return }
        guard let lease = try? DAVProcessLease(root,"round") else { return }
        defer { withExtendedLifetime(lease) {} }
        if DAVLocalDispatch.present(DAVPublicationCut.url(root)) { DAVLocalDispatch.suspend(root);return }
        guard (try? pending(root)) == false else { return }
        if root == BearyPaths.appSupport { DAVStorageIdentity.revokeIfPresent() }
    }
    static func read(_ root:URL,key:Data) throws -> Self? {
        let file = url(root)
        guard try DAVClearPlan.inode(file) != nil else { return nil }
        let handle = try FileHandle(forReadingFrom:file);defer { try? handle.close() }
        let limit = 32<<20
        guard let bytes = try handle.read(upToCount:limit+1),bytes.count <= limit else { throw DAVGeneration.Fault.incomplete }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:SymmetricKey(data:key),authenticating:domain)
        return try JSONDecoder().decode(Self.self,from:data)
    }
    fileprivate func publish(_ root:URL,key:Data,prior:Self?,valid:() -> Bool) throws {
        let file = Self.url(root),tmp = root.appendingPathComponent(".dav-claim-"+UUID().uuidString)
        guard valid(),try Self.read(root,key:key) == prior,
              let bytes = try AES.GCM.seal(DAVGeneration.encode(self),using:SymmetricKey(data:key),authenticating:Self.domain).combined,
              bytes.count <= 32<<20 else { throw DAVGeneration.Fault.forbidden }
        defer { try? FileManager.default.removeItem(at:tmp) }
        try bytes.write(to:tmp,options:[.withoutOverwriting,.completeFileProtection])
        guard DAVRestoreJournal.syncFile(tmp),valid(),try Self.read(root,key:key) == prior else { throw DAVGeneration.Fault.competing }
        let result = prior == nil ? Darwin.link(tmp.path,file.path) : Darwin.rename(tmp.path,file.path)
        guard result == 0,DAVRestoreJournal.syncFile(file),try Self.read(root,key:key) == self,valid() else { throw DAVGeneration.Fault.incomplete }
    }
    static func inspect(_ root:URL,config:Config,identity:DAVStorageIdentity) throws -> Self? {
        guard identity == config.storage,identity.account == config.account,identity.route == config.route else { throw DAVGeneration.Fault.forbidden }
        let claim = try read(root,key:config.key),names = try candidates(root)
        let operation = config.staged?.operation ?? config.publication?.operation ?? claim?.stage.operation
        guard let operation else {
            guard names.isEmpty else { throw DAVGeneration.Fault.competing };return nil
        }
        let directory = DAVClearPlan.stage(root,operation)
        guard names.allSatisfy({ $0 == directory.lastPathComponent }) else { throw DAVGeneration.Fault.competing }
        let actual = try DAVClearPlan.inode(directory,directory:true)
        if let claim {
            guard claim.identity == identity,try claim.stage.binding == identity.binding,
                  claim.stage.operation == operation,config.publication == nil || config.publication?.operation == operation,
                  config.staged == claim.stage || (config.staged == nil && claim.node == nil && actual == nil && (config.sequence == claim.sequence || config.clearPlan?.identity == identity))
            else { throw DAVGeneration.Fault.competing }
            if actual != nil && claim.node != actual {
                guard claim.node == nil,try FileManager.default.contentsOfDirectory(atPath:directory.path).isEmpty else { throw DAVGeneration.Fault.competing }
            }
        } else if actual != nil {
            // Legacy R21: an authenticated plan plus exact hash inventory is
            // mandatory. A bare prefix match stays isolated in place.
            guard config.staged != nil || config.publication != nil else { throw DAVGeneration.Fault.forbidden }
            _ = try DAVClearPlan.prepare(config,root:root,identity:identity)
        }
        return claim
    }
    // Explicit clear may retire an R21 pre-publication copy after a switch
    // rotated the old salt. Never restore from that copy or adopt its route.
    // Require the old authenticated operation AND the same physical archive.
    static func legacyClear(_ c:Config,root:URL,original:DAVStorageIdentity,live:DAVStorageIdentity) throws -> Bool {
        guard c.storage == original,c.account == live.account,original.account == live.account,
              original.directory == live.directory,original.route == live.route,c.route == live.route,
              c.publication == nil,c.davInstall == nil,c.installTip == nil,c.clearPlan == nil,
              let stage = c.staged,try stage.binding == original.binding,c.installBinding == stage.binding,
              !DAVLocalDispatch.present(url(root)),!DAVLocalDispatch.present(DAVPublicationCut.url(root)),
              !DAVLocalDispatch.present(DAVLocalDispatch.suspended(root)),
              try candidates(root) == [DAVClearPlan.stage(root,stage.operation).lastPathComponent],
              stage.hashes == Set(stage.hashes).sorted() else { return false }
        _ = try DAVClearPlan.prepare(c,root:root,identity:original)
        return true
    }
    static func reserve(_ root:URL,config:Config,identity:DAVStorageIdentity,stage:Config.Stage,valid:() -> Bool) throws -> Self {
        guard valid(),try identity.binding == stage.binding,let seq = config.sequence,
              stage.hashes == Set(stage.hashes).sorted(),stage.hashes.allSatisfy(BearyCloudKitSync.isContentHash) else { throw DAVGeneration.Fault.forbidden }
        if let existing = try inspect(root,config:config,identity:identity) {
            guard existing.stage == stage else { throw DAVGeneration.Fault.competing };return existing
        }
        let prior = try DAVClearPlan.inode(DAVClearPlan.stage(root,stage.operation),directory:true)
        guard prior == nil || config.staged == stage else { throw DAVGeneration.Fault.competing }
        var claim = Self(identity:identity,stage:stage,sequence:seq,node:prior)
        if prior == nil { claim.completed = [:] }
        else {
            let fd = try claim.openStage(root);defer { Darwin.close(fd) }
            var ids = [String:FileID]()
            for hash in stage.hashes {
                if let file = try FileID.at(fd,hash) { ids[hash] = file.0 }
            }
            claim.completed = ids
        }
        try claim.publish(root,key:config.key,prior:nil,valid:valid)
        return claim
    }
    func pin(_ root:URL,key:Data,valid:() -> Bool) throws -> Self {
        let dir = DAVClearPlan.stage(root,stage.operation)
        guard valid(),try Self.read(root,key:key) == self,let actual = try DAVClearPlan.inode(dir,directory:true) else { throw DAVGeneration.Fault.competing }
        if let node { guard node == actual else { throw DAVGeneration.Fault.competing };return self }
        guard try FileManager.default.contentsOfDirectory(atPath:dir.path).isEmpty else { throw DAVGeneration.Fault.competing }
        var pinned = Self(identity:identity,stage:stage,sequence:sequence,node:actual)
        pinned.completed = [:]
        try pinned.publish(root,key:key,prior:self,valid:valid)
        return pinned
    }
    static func cleanup(_ root:URL,config:Config,identity:DAVStorageIdentity,valid:() -> Bool) throws {
        var owner = try inspect(root,config:config,identity:identity)
        let plan = try DAVClearPlan.prepare(config,root:root,identity:identity)
        if var next = owner,next.retirement == nil {
            next.retirement = plan
            try next.publish(root,key:config.key,prior:owner,valid:valid)
            owner = next
        }
        func admitted() -> Bool {
            guard valid() else { return false }
            if let owner { return (try? read(root,key:config.key)) == owner }
            return !DAVLocalDispatch.present(url(root))
        }
        try plan.walk(root,remove:true,authorized:admitted)
        try owner?.retire(root,key:config.key,valid:valid)
    }
    func retire(_ root:URL,key:Data,valid:() -> Bool) throws {
        guard valid(),try Self.read(root,key:key) == self,try Self.candidates(root).isEmpty,
              !DAVLocalDispatch.present(DAVPublicationCut.url(root)),valid() else { throw DAVGeneration.Fault.competing }
        let fd = Darwin.open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw DAVGeneration.Fault.incomplete };defer { Darwin.close(fd) }
        guard Darwin.unlinkat(fd,Self.url(root).lastPathComponent,0) == 0,Darwin.fsync(fd) == 0 else { throw DAVGeneration.Fault.incomplete }
    }
}
// One unfinished file at a time under the nonblocking round lease. The
// declaration is durable before creation, and the inode before any plaintext.
extension DAVStageOwner {
    typealias Fault = DAVGeneration.Fault
    struct FileID: Codable, Equatable {
        let device:Int64
        let inode:UInt64
        let seconds:Int64
        let nanos:Int64
        init(_ st:stat) throws {
            guard st.st_mode & S_IFMT == S_IFREG,st.st_nlink == 1,st.st_birthtimespec.tv_sec > 0 else { throw Fault.forbidden }
            device = Int64(st.st_dev);inode = UInt64(st.st_ino)
            seconds = Int64(st.st_birthtimespec.tv_sec);nanos = Int64(st.st_birthtimespec.tv_nsec)
        }
        static func at(_ dir:Int32,_ name:String) throws -> (FileID,Int64)? {
            var st = stat()
            guard Darwin.fstatat(dir,name,&st,AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil };throw Fault.incomplete
            }
            return (try FileID(st),Int64(st.st_size))
        }
    }
    struct Partial:Codable,Equatable {
        let token:UUID
        let hash:String
        let limit:Int64
        var file:FileID?
        var name:String { ".part-"+token.uuidString }
    }
    enum Point:CaseIterable { case declared,created,pinned,chunk,synced,renamed,durable,recorded }
    func openStage(_ root:URL) throws -> Int32 {
        let url = DAVClearPlan.stage(root,stage.operation)
        let fd = Darwin.open(url.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Fault.incomplete }
        var st = stat()
        guard Darwin.fstat(fd,&st) == 0,UInt64(st.st_ino) == node else { Darwin.close(fd);throw Fault.competing }
        return fd
    }
    func validatePartial(_ fd:Int32) throws {
        guard let p = partial else { return }
        guard stage.hashes.contains(p.hash),BearyCloudKitSync.isContentHash(p.hash),p.limit > 0 else { throw Fault.forbidden }
        let part = try FileID.at(fd,p.name),final = try FileID.at(fd,p.hash)
        if let part {
            guard final == nil,part.1 <= p.limit,(p.file == part.0 || (p.file == nil && part.1 == 0)) else { throw Fault.competing }
        } else if let final {
            guard final.0 == p.file,final.1 == p.limit else { throw Fault.competing }
        }
    }
    mutating func receive(_ root:URL,key:Data,hash:String,size:Int64,valid:@escaping () -> Bool,
                          checkpoint:@escaping (Point)throws -> Void = { _ in },stream:((Data)throws -> Void)throws -> Void) throws {
        guard day == nil,retirement == nil,valid(),stage.hashes.contains(hash),BearyCloudKitSync.isContentHash(hash),size > 0,size <= 16384 * 1048576,
              try Self.read(root,key:key) == self else { throw Fault.forbidden }
        let dir = DAVClearPlan.stage(root,stage.operation),fd = try openStage(root);defer { Darwin.close(fd) }
        let final = dir.appendingPathComponent(hash)
        func owned(_ claim:Self) throws {
            guard valid(),try DAVClearPlan.inode(dir,directory:true) == claim.node,try Self.read(root,key:key) == claim else { throw Fault.competing }
        }
        try validatePartial(fd)
        if let p = partial { guard p.hash == hash,p.limit == size else { throw Fault.competing } }
        if let prior = try FileID.at(fd,hash) {
            let expected = partial?.file ?? completed?[hash]
            guard prior.1 == size,(completed == nil && expected == nil) || prior.0 == expected,
                  BearyCloudKitSync.verifyMediaFile(at:final,expectedHash:hash,expectedSize:size),
                  try FileID.at(fd,hash)?.0 == prior.0,Darwin.fsync(fd) == 0 else { throw Fault.competing }
            if partial != nil { try record(root,key:key,hash:hash,file:prior.0,valid:valid) }
            return
        }
        guard completed?[hash] == nil else { throw Fault.incomplete }
        if completed == nil {
            var adopted = self,ids = [String:FileID]()
            for name in stage.hashes {
                if let file = try FileID.at(fd,name) {
                    guard BearyCloudKitSync.verifyMediaFile(at:dir.appendingPathComponent(name),expectedHash:name) else { throw Fault.competing }
                    ids[name] = file.0
                }
            }
            adopted.completed = ids;try adopted.publish(root,key:key,prior:self,valid:valid);self = adopted
        }
        if partial == nil {
            var next = self;next.partial = Partial(token:UUID(),hash:hash,limit:size,file:nil)
            try next.publish(root,key:key,prior:self,valid:valid);self = next
            try checkpoint(.declared)
        }
        guard var p = partial else { throw Fault.incomplete }
        try owned(self)
        let exists = try FileID.at(fd,p.name) != nil
        guard exists || p.file == nil else { throw Fault.competing }
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (exists ? 0 : O_CREAT | O_EXCL)
        let raw = Darwin.openat(fd,p.name,flags,mode_t(0o600))
        guard raw >= 0 else { throw Fault.incomplete }
        let handle = FileHandle(fileDescriptor:raw,closeOnDealloc:true);defer { try? handle.close() }
        var st = stat()
        guard Darwin.fstat(raw,&st) == 0 else { throw Fault.incomplete }
        let file = try FileID(st)
        guard try FileID.at(fd,p.name)?.0 == file,p.file == file || (p.file == nil && st.st_size == 0) else { throw Fault.competing }
        try checkpoint(.created)
        let partialURL = dir.appendingPathComponent(p.name)
        try DAVPlaintextProtection.requireComplete(at:partialURL)
        guard valid(),try FileID.at(fd,p.name)?.0 == file else { throw Fault.forbidden }
        if p.file == nil {
            guard Darwin.fsync(raw) == 0,Darwin.fsync(fd) == 0 else { throw Fault.incomplete }
            p.file = file;var next = self;next.partial = p
            try next.publish(root,key:key,prior:self,valid:valid);self = next
        }
        try checkpoint(.pinned)
        let claim = self
        try owned(claim)
        guard try FileID.at(fd,p.name)?.0 == file else { throw Fault.competing }
        try handle.truncate(atOffset:0);try handle.seek(toOffset:0)
        var count:Int64 = 0,digest = SHA256()
        try stream { bytes in
            guard valid(),!bytes.isEmpty,Int64(bytes.count) <= size-count,
                  try FileID.at(fd,p.name)?.0 == file,try DAVClearPlan.inode(dir,directory:true) == claim.node else { throw Fault.forbidden }
            try handle.write(contentsOf:bytes);digest.update(data:bytes);count += Int64(bytes.count)
            try checkpoint(.chunk)
        }
        guard count == size,BearyCrypto.hex(digest.finalize()) == hash else { throw Fault.incomplete }
        try handle.synchronize();try checkpoint(.synced)
        try owned(claim)
        guard try FileID.at(fd,p.name)?.0 == file,try FileID.at(fd,hash) == nil,
              Darwin.renameatx_np(fd,p.name,fd,hash,UInt32(RENAME_EXCL)) == 0 else { throw Fault.competing }
        try checkpoint(.renamed)
        guard Darwin.fsync(fd) == 0,try FileID.at(fd,hash)?.0 == file,
              BearyCloudKitSync.verifyMediaFile(at:final,expectedHash:hash,expectedSize:size) else { throw Fault.incomplete }
        try checkpoint(.durable)
        try record(root,key:key,hash:hash,file:file,valid:valid);try checkpoint(.recorded)
    }
    private mutating func record(_ root:URL,key:Data,hash:String,file:FileID,valid:() -> Bool) throws {
        var next = self;next.partial = nil
        var recorded = completed ?? [:];recorded[hash] = file;next.completed = recorded
        try next.publish(root,key:key,prior:self,valid:valid);self = next
    }
}
// Day bytes never enter a system temporary directory. Only this authenticated
// operation can name the private file. Recovery discards, never republishes,
// an uncommitted day; the normal row CAS must prepare it again.
final class DAVDayWriter {
    typealias ID = DAVStageOwner.FileID
    typealias Fault = DAVGeneration.Fault
    struct Intent:Codable,Equatable {
        let token:UUID
        let primary:String
        let prior:String?
        let digest:String
        let length:Int64
        let count:Int
        let nextCount:Int
        var file:ID?
        var name:String { ".row-"+token.uuidString }
    }
    enum Point:CaseIterable { case declared,empty,pinned,partial,synced,renamed,verified,retired }
    let root:URL
    let key:Data
    let operation:UUID
    let account:Int
    let fd:Int32
    private let original:DAVStageOwner
    private let authorized:() -> Bool
    #if DEBUG
    var stop:((Point) -> Bool)?
    #endif
    init(root:URL,key:Data,claim:DAVStageOwner,authorized:@escaping () -> Bool) throws {
        guard authorized(),claim.partial == nil,claim.retirement == nil,
              try DAVStageOwner.read(root,key:key) == claim else { throw Fault.forbidden }
        self.root = root;self.key = key;self.original = claim;self.operation = claim.stage.operation
        self.account = claim.identity.account;self.authorized = authorized
        self.fd = try claim.openStage(root)
    }
    deinit { Darwin.close(fd) }
    func pass(_ point:Point) -> Bool {
        #if DEBUG
        if stop?(point) == true { return false }
        #endif
        return true
    }
    var dir:URL { DAVClearPlan.stage(root,operation) }
    func state() throws -> DAVStageOwner {
        guard authorized(),let owner = try DAVStageOwner.read(root,key:key),owner.stage == original.stage,
              owner.identity == original.identity,owner.sequence == original.sequence,owner.node == original.node,
              owner.partial == nil,owner.retirement == nil,try DAVClearPlan.inode(dir,directory:true) == owner.node else { throw Fault.competing }
        return owner
    }
    private func update(_ old:DAVStageOwner,_ intent:Intent?) throws {
        var next = old;next.day = intent
        try next.publish(root,key:key,prior:old,valid:authorized)
    }
    func prepare(primary:URL,previous:Data?,bytes:Data,count:Int,nextCount:Int) throws -> Intent {
        var owner = try state()
        guard try DAVClearPlan.digest(primary) == previous.map(BearyWebDAV.hash),owner.day == nil,primary.lastPathComponent.hasSuffix(".json"),count >= 0,nextCount >= 0 else { throw Fault.competing }
        var intent = Intent(token:UUID(),primary:primary.lastPathComponent,prior:previous.map(BearyWebDAV.hash),
                            digest:BearyWebDAV.hash(bytes),length:Int64(bytes.count),count:count,nextCount:nextCount)
        try update(owner,intent);guard pass(.declared),authorized() else { throw Fault.forbidden }
        let raw = Darwin.openat(fd,intent.name,O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC,mode_t(0o600))
        guard raw >= 0 else { throw Fault.incomplete }
        let handle = FileHandle(fileDescriptor:raw,closeOnDealloc:true);defer { try? handle.close() }
        var st = stat();guard Darwin.fstat(raw,&st) == 0,pass(.empty) else { throw Fault.incomplete }
        let file = try ID(st),path = dir.appendingPathComponent(intent.name)
        guard try ID.at(fd,intent.name)?.0 == file else { throw Fault.competing }
        try DAVPlaintextProtection.requireComplete(at:path)
        guard authorized(),try ID.at(fd,intent.name)?.0 == file else { throw Fault.forbidden }
        guard Darwin.fsync(raw) == 0,Darwin.fsync(fd) == 0 else { throw Fault.incomplete }
        owner = try state();guard owner.day == intent else { throw Fault.competing }
        intent.file = file;try update(owner,intent)
        guard pass(.pinned),try state().day == intent else { throw Fault.forbidden }
        let split = bytes.count/2
        for part in [bytes.prefix(split),bytes.suffix(bytes.count-split)] {
            guard authorized(),try ID.at(fd,intent.name)?.0 == file else { throw Fault.competing }
            try handle.write(contentsOf:part)
            guard pass(.partial) else { throw Fault.incomplete }
        }
        try handle.synchronize()
        guard Darwin.fsync(fd) == 0,pass(.synced),try state().day == intent,
              try DAVClearPlan.digest(path) == intent.digest,try ID.at(fd,intent.name)?.0 == file else { throw Fault.incomplete }
        return intent
    }
    func rename(_ intent:Intent,to directory:Int32,name:String,create:Bool) -> Int32 {
        guard let file = intent.file,intent.primary == name,let item = try? ID.at(fd,intent.name),
              item.0 == file,item.1 == intent.length else { return -1 }
        return Darwin.renameatx_np(fd,intent.name,directory,name,create ? UInt32(RENAME_EXCL):0)
    }
    func recover(primary:URL,repair:(Int,Int) -> Bool) throws {
        let owner = try state();guard let intent = owner.day else { return }
        guard primary.lastPathComponent == intent.primary else { throw Fault.forbidden }
        if let item = try ID.at(fd,intent.name) {
            guard item.1 <= intent.length,(intent.file == item.0 || (intent.file == nil && item.1 == 0)),
                  authorized(),try ID.at(fd,intent.name)?.0 == item.0,Darwin.unlinkat(fd,intent.name,0) == 0 else { throw Fault.competing }
        } else if let file = intent.file {
            var info = stat()
            if Darwin.lstat(primary.path,&info) == 0,try ID(info) == file {
                guard try DAVClearPlan.digest(primary) == intent.digest,DAVRestoreJournal.syncFile(primary),
                      authorized(),repair(intent.count,intent.nextCount),pass(.verified) else { throw Fault.incomplete }
            } else {
                guard try DAVClearPlan.digest(primary) == intent.prior else { throw Fault.competing }
            }
        }
        guard Darwin.fsync(fd) == 0,try ID.at(fd,intent.name) == nil,authorized() else { throw Fault.incomplete }
        try update(owner,nil);guard pass(.retired) else { throw Fault.incomplete }
    }
}