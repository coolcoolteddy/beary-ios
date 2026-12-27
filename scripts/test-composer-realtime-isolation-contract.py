"""Pure synthetic interleavings and source contracts. No app data, devices or network."""
from pathlib import Path
import unittest
a = Path(__file__).resolve().parents[1] / 'ios/App/App'
def source(name):
    return (a / ('Beary'+name+'.swift')).read_text(encoding='utf8')
class Wiring(unittest.TestCase):
    def test_boundaries(self):
        v,t,d,r = map(source, ['ComposerViewController','ComposerText','ComposerDraft','RealtimeEditor'])
        b = d.split('private func beginDraftDocumentReplacement()')[1]
        self.assertLess(b.index('retireRealtimeEditor()'), b.index('draftDocumentIdentity.replace()'))
        self.assertLess(b.index('setBodyAttributedText(content)'), b.index('startRealtimeEditorIfEligible()'))
        for s in ('pendingRemoteBodyText','?? pending','onRemoteText','realtimeSession?.localTextChanged'):
            self.assertNotIn(s,t+v+r)
        for s in ('realtimeOrigin','origin.isCurrent','editDocumentClearIsCurrent','composerOriginAccountId','draftDocumentIdentity.generation','realtimeSession === session','BearySyncRouter.lanEpoch','!composerDeviceOnly','retireRealtimeEditor()'):
            self.assertIn(s,v)
        for s in ('acceptsRealtime','session.accepts','current: self.committedContent()','session.localTextChanged','writingToolsSessionActive'):
            self.assertIn(s,t)
        for s in ('self.connection === conn','origin.isRevisionCurrent','lifetime.stop()','pendingNodes','document.text.utf8','self.accepts('):
            self.assertIn(s,r)
        self.assertNotIn('document.merge(nodes)',r.split('case "ops":')[1])
        self.assertNotIn('saveDraft',r)
    def test_early_retirement_and_restart(self):
        v=source('ComposerViewController')
        d=source('ComposerDraft')
        for key in ('currentDraftId','draftClientReq'):
            self.assertIn('willSet { if newValue != '+key+' { realtimeContextChanged() } }',v)
        self.assertIn('if oldValue != currentDraftId { invalidateHandoffDonation(clearProof: true) }',v)
        retire=v.split('func retireRealtimeEditor()')[1].split('private func realtimeContextChanged')[0]
        for part in ('realtimePresentation = UUID()', 'realtimeSession = nil','pendingRealtime = nil','previous?.stop()'):
            self.assertIn(part,retire)
        for part in ('setBody','draftTimer','resetEditor','cancelUpload','draftClientReq =','currentDraftId ='):
            self.assertNotIn(part,retire)
        self.assertIn('self.realtimePresentation == presentation',v)
        self.assertIn('self.realtimeDraftBox == boxID',d)
        self.assertIn('self.retireRealtimeEditor()',d.split('let openBox:')[1].split('let box =')[0])
        self.assertIn('retireRealtimeEditor()',v.split('override func viewWillDisappear')[1].split('override func viewDidDisappear')[0])
        self.assertIn('retireRealtimeEditor()',v.split('func setHandoffPaneParked')[1].split('private var isHandoffActuallyVisible')[0])
    def test_operation_order(self):
        v,t,r,m=map(source,['ComposerViewController','ComposerText','RealtimeEditor','DraftModels'])
        flush=t.split('func flushRealtimeOperations()')[1].split('func committedContent')[0]
        def ordered(s,*tokens):
            start=0
            for token in tokens:
                self.assertIn(token,s[start:],token)
                start=s.index(token,start)+len(token)
        ordered(flush,'textView.markedTextRange == nil','!writingToolsSessionActive','pendingRealtime = nil','session.subscription == pending.subscription','acceptsRealtime(session)','session.accepts(pending.revision)','session.consumeRemoteOperations','acceptsRealtime(session)','pending.permitsReplacement','setBodyAttributedText(text)','editorEditVersion += 1','scheduleDraftSave()')
        ordered(r.split('func consumeRemoteOperations')[1],'accepts(revision)','applyLocalChangeOnQueue','accepts(revision)','document.text.utf8.elementsEqual(local.utf8)','self.replica.project(self.pendingNodes','DispatchQueue.main.async','self.accepts(revision)','decision = apply(projection.text)','self.queue.async','self.replica.acknowledge','case .committed:','self.pendingNodes.removeFirst(count)')
        ordered(r.split('func stop()')[1],'lifetime.stop()', 'onRemoteOperations = nil','queue.async { [self]','connection?.cancel()')
        ordered(t.split('func textViewWritingToolsDidEnd')[1],'let pending = pendingRealtime','DispatchQueue.main.async','draftDocumentIdentity.matches(document)','self.pendingRealtime == pending')
        ordered(v.split('session.onRemoteOperations =')[1],'self.acceptsRealtime(session)','session.accepts(revision)','self.pendingRealtime =','self.flushRealtimeOperations()')
        ordered(t.split('func textViewDidChange(')[1],'acceptsRealtime(session)','session.localTextChanged','scheduleDraftSave()')
        self.assertIn('current.utf8.elementsEqual(local.utf8)',m)
        self.assertIn('!merged.utf8.elementsEqual(local.utf8)',m)
        self.assertIn('BearyLANSyncEnabled.isEnabled',v)
        self.assertIn('BearySyncRouter.lanEpoch != scope.lanEpoch',r)
        self.assertIn('guard encrypted, !stopped',r)
        self.assertIn('let realtimeOrigin = BearyHandoffDraftTarget.current',v)
        self.assertIn('self.connection === conn',r.split('func receiveLoop()')[1])
        self.assertIn('self.connection === conn',r.split('conn.stateUpdateHandler')[1].split('conn.start')[0])
class Editor:
    def __init__(self):
        self.doc=0
        self.user=self.auth=self.clear=self.lan=self.presentation=self.session=self.conn=1
        self.online=True
        self.sent=[]; self.saved=[]
        self.open("A","A")
    def ticket(self):
        return self.name,self.doc,self.user,self.auth,self.clear,self.lan,self.presentation,self.session,self.conn
    def retire(self):
        self.session+=1; self.pending={}; self.active=None
    def open(self,name,text,success=True):
        if not success: return
        self.retire(); self.doc+=1; self.name=name; self.text=text; self.start()
    def start(self):
        self.retire()
        if self.online: self.active=self.ticket()
    def edit(self,text):
        self.text=text
        if self.online and self.active==self.ticket(): self.sent.append((self.active,text))
    def receive(self,key,i,suffix,marked=False):
        if not self.online or key!=self.active or key!=self.ticket(): return
        self.pending.setdefault(i,suffix)
        if not marked: self.flush(key)
    def flush(self,key):
        if not self.online or key!=self.active or key!=self.ticket(): return
        for i,s in self.pending.items():
            if (key,i) not in self.saved:
                self.text+=s; self.saved.append((key,i))
        self.pending={}
class Synthetic(unittest.TestCase):
    def test_switch(self):
        for target in ('B','A'):
            e=Editor(); old=e.ticket(); e.receive(old,1,'x',True); e.open(target,'fresh')
            for i in range(100):
                e.edit('new'+str(i)); e.receive(old,i,'x'); e.flush(old)
            self.assertEqual('new99',e.text); self.assertFalse(e.saved)
            self.assertTrue(all(k==e.ticket() for k,_ in e.sent))
    def test_invalidate(self):
        for key in ('user','auth','clear','lan','presentation','session','conn','doc','online'):
            e=Editor(); k=e.ticket(); e.receive(k,1,'x',True)
            setattr(e,key,False if key=='online' else 2)
            e.edit('local'); e.flush(k); e.receive(k,2,'x')
            self.assertEqual(('local',[],[]),(e.text,e.saved,e.sent),key)
    def test_return_failure_and_duplicate(self):
        e=Editor(); first=e.ticket(); e.open('B','bad',False); e.edit('kept'); self.assertEqual(first,e.ticket())
        e.retire(); e.presentation+=1; e.start(); new=e.ticket()
        e.receive(new,2,'!',True); e.flush(first); e.receive(first,3,'x')
        e.edit('中文👋[gif:id]'); e.flush(new); e.receive(new,2,'!')
        self.assertEqual('中文👋[gif:id]!',e.text); self.assertEqual([(new,2)],e.saved)
    def test_aba(self):
        e=Editor(); k=e.ticket(); e.user=2; e.auth+=1; e.user=1; e.auth+=1
        e.receive(k,1,'x'); e.open('B','B'); e.open('A','same number')
        e.receive(k,1,'x'); self.assertEqual('same number',e.text)

class QueueContracts(unittest.TestCase):
    def test_remote_graph_changes_only_after_editor_ack(self):
        r,m,t=map(source,['RealtimeEditor','DraftModels','ComposerText'])
        self.assertNotIn('queue.sync',r)
        self.assertNotIn('func walk(',m)
        self.assertIn('struct BearyRealtimeDocument',m)
        self.assertIn('var graph = document\n        graph.merge(pendingNodes)',m)
        self.assertIn('current.id == id else { return .obsolete }',m)
        self.assertIn('current.delivery.subscription == active.subscription else { return .obsolete }',m)
        self.assertIn('current.delivery == active ? .committed : .retired',m)
        self.assertIn('document = current.graph',m)
        stage=r.split('func consumeRemoteOperations')[1].split('private func freezeRealtime')[0]
        self.assertNotIn('pendingNodes.removeAll()',stage)
        self.assertIn('self.pendingBytes -= bytes',stage)
        self.assertIn('self.freezeRealtime()',stage)
        self.assertIn('self.replica.deferred',stage)
        apply=t.split('session.consumeRemoteOperations')[1].split('func committedContent')[0]
        for s in ('self.acceptsRealtime(session)','session.accepts(pending.revision)',
                  'self.editorEditVersion == edit','self.textView.markedTextRange == nil',
                  'self.headlineField.markedTextRange == nil','!self.writingToolsSessionActive',
                  'self.committedContent().utf8.elementsEqual(local.utf8)','return .notApplied',
                  'self.committedContent().utf8.elementsEqual(text.utf8) ? .acceptedExact : .unknown'):
            self.assertIn(s,apply)
    def test_local_version_survives_rotation_and_handshake_preserves_graph(self):
        r,m,v=map(source,['RealtimeEditor','DraftModels','ComposerViewController'])
        local=r.split('func localTextChanged')[1].split('private func notifyPending')[0]
        self.assertIn('lifetime.noteInput()',local)
        self.assertIn('!self.stopped',local)
        self.assertNotIn('revision',local)
        self.assertNotIn('inputVersion',m.split('func rotate()')[1].split('func stop()')[0])
        self.assertIn('deferred = input',m)
        self.assertIn('replica.record(input, live: readyForOperations)',r)
        self.assertIn('guard readyForOperations, !stopped',r)
        self.assertIn('!replica.awaitingEditor',r.split('private func adopt')[1].split('lifetime.rotate()')[0])
        self.assertIn('message.diaryHash == diaryHash',r)
        self.assertIn('message.textHash == textHash(replica.document.text)',r)
        for part in (r.split('private func handleHello')[1],r.split('case "ready":')[1]):
            gate=part.split('readyForOperations = true')[0]
            self.assertIn('textHash(replica.document.text)',gate)
            self.assertIn('replica.localVersion == lifetime.localVersion',gate)
        self.assertNotIn('alignSeed(',m+r)
        self.assertIn('return live ? ops : []',m)
        self.assertNotIn('onLocalDivergence',r+v)
        self.assertNotIn('requireEditorSeed',r)
        self.assertIn('deferredRealtimeStart = realtimePresentation',v)


    def test_settlement_uses_subscription_then_connection_and_never_reseeds(self):
        r,m,v,t=map(source,['RealtimeEditor','DraftModels','ComposerViewController','ComposerText'])
        self.assertIn('mutating func acknowledge(',m)
        ack=m.split('mutating func acknowledge(')[1].split('\n    }')[0]
        self.assertNotIn('deferred',ack)
        self.assertNotIn('BearyRealtimeDocument(',ack)
        self.assertEqual(ack.count('document ='),1)
        for part in ['current.id == id','stage = nil','current.delivery.subscription == active.subscription',
                     'case .unknown:', 'isFrozen = true','return .freeze','case .notApplied:',
                     'return current.delivery == active ? .retry : .retired','case .acceptedExact:',
                     'document = current.graph','return current.delivery == active ? .committed : .retired']:
            self.assertIn(part,ack)
            ack=ack.split(part,1)[1]
        callback=r.split('func consumeRemoteOperations(')[1].split('private func freezeRealtime')[0]
        self.assertEqual(callback.count('removeFirst('),1)
        for part in ['self.accepts(revision) || self.lifetime.localVersion != version','decision = .notApplied',
                     'decision = apply(projection.text)','self.queue.async','!self.stopped','let active = self.delivery',
                     'self.replica.acknowledge','case .committed:', 'self.pendingNodes.removeFirst(count)',
                     'self.pendingBytes -= bytes','case .retry, .retired:', 'break','case .freeze:',
                     'self.freezeRealtime()', 'return','case .obsolete:', 'return',
                     'self.replica.deferred','self.applyLocalChangeOnQueue(latest)','self.notifyPending()','self.tryConnect()']:
            self.assertIn(part,callback)
            callback=callback.split(part,1)[1]
        before,after=t.split('session.consumeRemoteOperations')[1].split('func committedContent')[0].split('self.setBodyAttributedText(text)')
        self.assertEqual(before.count('return .notApplied'),3)
        self.assertNotIn('.notApplied',after)
        self.assertIn('return .unknown',after)
        self.assertIn('if text.utf8.elementsEqual(local.utf8) { return .acceptedExact }',before)
        self.assertEqual(v.count('BearyRealtimeEditorSession(scope:'),1)
        self.assertNotIn('replica =',r.split('// All callbacks')[1])

    def test_freeze_is_local_and_blocks_reconnect_during_settlement(self):
        r,m,v=map(source,['RealtimeEditor','DraftModels','ComposerViewController'])
        self.assertIn('private func freezeRealtime()',r)
        freeze=r.split('private func freezeRealtime()')[1].split('private func applyLocalChangeOnQueue')[0]
        for s in ['teardownConnection()','listener?.cancel()', 'browser?.cancel()', 'report(.disconnected)']:
            self.assertIn(s,freeze)
        for s in ['.async', 'replica =', 'lifetime.stop', 'start(', 'saveDraft', 'setBody']:
            self.assertNotIn(s,freeze)
        for name in ['adopt','tryConnect','notifyPending']:
            gate=r.split('private func '+name+'(')[1].split('else {')[0]
            self.assertIn('!replica.isFrozen',gate)
            self.assertIn('!replica.awaitingEditor',gate)
        self.assertIn('guard !isFrozen, !awaitingEditor',m)
        self.assertIn('guard !isFrozen else { return nil }',m)
        self.assertIn('if live || wasDeferred { isFrozen = true }',m)
        self.assertIn('guard realtimeSession == nil, let scope = realtimeScope',v)
        self.assertIn('guard !stopped, !replica.isFrozen else { return }',r)
        self.assertIn('readyForOperations, !replica.isFrozen',r)

class LegacyInterop(unittest.TestCase):
    # Frozen from c2568be8. Fingerprint the production bodies (including the
    # frame prefix), not a second implementation of the editing algorithm.
    def test_main_wire_and_graph_functions(self):
        from hashlib import sha256
        r,m=map(source,['RealtimeEditor','DraftModels'])
        combined=(r+'\n'+m).replace('mutating func ','func ')
        def body(start,end='\n    }'):
            p=combined.index(start)
            return combined[p:combined.index(end,p)]
        parts=[body('struct BearyRealtime'+s+':','\n}') for s in ('Node','Message')]
        parts += [body('    private var diaryHash:'),body('    init(text: String, deviceTag:')]
        parts += [body('    private func '+s+'(') for s in ('proof','deriveKey','textHash','sendPlain','send')]
        parts += [body('    func '+s+'(') for s in ('applyLocalChange','merge')]
        parts += [body('        var length = UInt32(payload.count','        frame.append(payload)')]
        self.assertEqual(sha256('\n'.join(parts).encode()).hexdigest(),
                         '2f630543a08516ffd96a6992fb6e1c8328086025e85642fe6cbe246aae15eb03')
        self.assertIn('frame.append(payload)',r)
        self.assertIn('static let serviceType = "_beary-edit._tcp"',r)
        self.assertIn('String(BearyLANPairingManager.shared.localPeerID.prefix(8))',r)

    def test_mixed_roles_main_hello_proof_and_ready(self):
        # Fixtures are the decoded hello and ready values. No live keys or sockets.
        import base64, hashlib, hmac, json
        r,v,m=map(source,['RealtimeEditor','ComposerViewController','DraftModels'])
        if 'init(diaryKey: String' in r:
            self.assertIn('let diaryKey = editingEntry?.id ?? currentDraftId',v)
            self.assertIn('self.diaryKey = diaryKey',r)
        else:
            self.assertIn('self.diaryKey = scope.subject.key',r)
            self.assertIn('case .draft(let id, _), .entry(let id): return id',m)
        if 'private var replica: BearyRealtimeReplica' not in r:
            self.assertIn('textHash: textHash(document.text)',r)
            self.assertIn('message.textHash == textHash(document.text)',r)
        else:
            self.assertIn('let bodyHash = textHash(replica.document.text)',r)
            self.assertIn('textHash: bodyHash',r)
            self.assertIn('message.textHash == textHash(replica.document.text)',r)
        for token in ('SHA256.hash(data: Data(diaryKey.utf8))','SHA256.hash(data: Data(text.utf8))',
                      r'for: Data("\(nonce)|\(diaryHash)".utf8)','message.diaryHash == diaryHash',
                      'message.proof == proof(psk: psk, nonce: nonce)',
                      'diaryHash: diaryHash, nonce: nonce','proof: proof(psk: psk, nonce: nonce)',
                      'return Data(mac).base64EncodedString()','kind: "ready", textHash:'):
            self.assertIn(token,r)
        for key,text,identity,proof,ready in [
            ('A-draft','A中👋[gif:x]',
             'bbb54bf8ea1d759cdc90c030f3cf618c3f8ab9096318caef52928c3771e98e05',
             'acLY7oyvjHWoi8D9hm9MWAYApiWlpfQ42EiCF0hZQ0Q=',
             '949f08f2ee7bb55bbcdc0033dbf2c5be1fed4b6951749f57410b1adf328a7593'),
            ('entry.2','e\u0301\n[mood:b]',
             'c377f159746fef06102a8af07a77037e8791b3095e867917b5fc5bd5daf6b192',
             'UsH91x7yjCCxPHjNaRLZlkPgwxsH8TY9cP4FX6t0+SA=',
             '24c1575e22e72644410dbe1df871f45c4c209736e349508edbdd82bd5b1028e2')]:
            digest=lambda s:hashlib.sha256(s.encode()).hexdigest()
            def sign(nonce,d):
                mac=hmac.digest(bytes(range(32)),(nonce+'|'+d).encode(),'sha256')
                return base64.b64encode(mac).decode()
            hello=dict(kind='hello',peerId='synthetic',diaryHash=identity,nonce='fixture-nonce',proof=proof)
            remote=json.loads(json.dumps(hello))
            self.assertEqual(remote['diaryHash'],digest(key))
            self.assertEqual(remote['proof'],sign(remote['nonce'],digest(key)))
            self.assertEqual(dict(kind='ready',textHash=digest(text)),dict(kind='ready',textHash=ready))
            outbound=dict(hello,diaryHash=digest(key),proof=sign('fixture-nonce',digest(key)))
            self.assertEqual(json.loads(json.dumps(outbound)),hello)
            self.assertNotEqual(digest(key+'!'),identity)
            self.assertNotEqual(digest(text+'!'),ready)

    def test_offline_record_does_not_reset_the_graph_or_publish_a_stale_version(self):
        m,r=map(source,['DraftModels','RealtimeEditor'])
        self.assertIn('mutating func record(',m)
        record=m.split('mutating func record(')[1].split('mutating func project(')[0]
        self.assertNotIn('BearyRealtimeDocument(',record)
        self.assertNotIn('alignSeed',r+m)
        self.assertNotIn('beary-seeded-rga-v1',r)
        for token in ('var next = document','next.applyLocalChange(newText: input.text)',
                      'guard next.text.utf8.elementsEqual(input.text.utf8) else {','if live || wasDeferred { isFrozen = true }','return nil',
                      'document = next','localVersion = input.version','return live ? ops : []'):
            self.assertIn(token,record)
            record=record.split(token,1)[1]
        self.assertIn('if replica.isFrozen { freezeRealtime() }',r)
        for part in (r.split('private func handleHello')[1],r.split('case "ready":')[1]):
            gate=part.split('readyForOperations = true')[0]
            self.assertEqual(gate.count('replica.localVersion == lifetime.localVersion'),2)
            self.assertNotIn('replica =',gate)

# Executable schedule model, intentionally separate from native replica tests.
# Real FIFO workers with barriers, no sleeps, sockets or editor files.
class Interleavings(unittest.TestCase):
    def test_disconnect_before_ui_and_after_ui_before_ack(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Event
        for early in (True,False):
            e=Editor()
            key=e.ticket()
            graph=[e.text]
            gate=Event()
            with ThreadPoolExecutor(1) as worker, ThreadPoolExecutor(1) as ui:
                def project():
                    return key,graph[0]+'!'
                def render(stage):
                    self.assertTrue(gate.wait(3))
                    if e.ticket()!=stage[0]: return False
                    e.text=stage[1]
                    return True
                def disconnect():
                    e.conn+=1
                def finish(stage,accepted):
                    if accepted and e.ticket()[:-1]==stage[0][:-1]: graph[0]=stage[1]
                stage=worker.submit(project).result(3)
                renderer=ui.submit(render,stage)
                if early: worker.submit(disconnect).result(3)
                gate.set()
                accepted=renderer.result(3)
                if not early: worker.submit(disconnect).result(3)
                self.assertEqual(graph[0],'A')
                worker.submit(finish,stage,accepted).result(3)
                self.assertEqual((graph[0],e.text),('A','A') if early else ('A!','A!'))
    def test_local_input_queued_behind_adopt_and_teardown(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Event
        for reopen in (False,True):
            e=Editor()
            key=e.ticket()
            graph=[e.text]
            gate=Event()
            with ThreadPoolExecutor(1) as worker:
                def rotate():
                    self.assertTrue(gate.wait(3))
                    e.conn+=2
                def local(value):
                    if key[:-1]==e.ticket()[:-1]: graph[0]=value
                rotate_job=worker.submit(rotate)
                change=worker.submit(local,'A中👋')
                if reopen: e.open('A','fresh'); graph[0]=e.text
                gate.set()
                rotate_job.result(3)
                change.result(3)
                self.assertEqual(graph[0],'fresh' if reopen else 'A中👋')

    def test_peer_tombstone_after_ack_rotation_and_local_input(self):
        from concurrent.futures import ThreadPoolExecutor
        for rotate in (True,False):
            for outcome in ('acceptedExact','notApplied','unknown'):
                for edit in ('','x'):
                    e=Editor()
                    ticket=e.ticket()
                    graph={'seed:0':'A'}
                    staged=dict(graph,**{'peer:1':'!'})
                    pending=['peer:1','later']
                    def apply():
                        if outcome=='acceptedExact': e.text='A!'
                        if outcome=='unknown': e.text='actual'
                        e.text+=edit
                    def teardown():
                        e.conn+=1
                        pending.clear()
                    def settle():
                        if outcome=='unknown': return False
                        if outcome=='acceptedExact':
                            graph.update(staged)
                            if ticket==e.ticket(): pending.pop(0)
                        if edit: graph['local:1']=edit
                        return True
                    with ThreadPoolExecutor(1) as worker, ThreadPoolExecutor(1) as ui:
                        ui.submit(apply).result(3)
                        if rotate: worker.submit(teardown).result(3)
                        live=worker.submit(settle).result(3)
                        if outcome=='unknown':
                            self.assertFalse(live)
                            self.assertEqual(graph,{'seed:0':'A'})
                            self.assertEqual(e.text,'actual'+edit)
                            continue
                        self.assertEqual(''.join(graph.values()),e.text)
                        self.assertEqual(pending,[] if rotate else ['later'] if outcome=='acceptedExact' else ['peer:1','later'])
                        if rotate: e.conn+=1
                        if outcome=='acceptedExact':
                            reset={'seed:0':'A','seed:1':'!'}
                            reset.pop('peer:1',None)
                            self.assertEqual(''.join(reset.values()),'A!')
                            self.assertEqual(worker.submit(graph.pop,'peer:1').result(3),'!')
                        self.assertEqual(''.join(graph.values()),'A'+edit)

if __name__=='__main__': unittest.main(verbosity=2)
