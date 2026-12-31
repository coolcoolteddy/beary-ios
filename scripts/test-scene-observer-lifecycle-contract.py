#!/usr/bin/env python3
"""Source wiring and synthetic reconnect interleavings; no Darwin/CK calls."""
from pathlib import Path
import unittest

ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'ios/App/App'
SCENE=(APP/'SceneDelegate.swift').read_text().split('final class BearyChromeViewController',1)[0]
CAP=(APP/'BearyCaptureQueue.swift').read_text()
QUICK=(APP/'BearyQuickWriteIntent.swift').read_text()

def part(src,a,b): return src.split(a,1)[1].split(b,1)[0]

class Wake:
    def __init__(self): self.registrations=0; self.token=0; self.handler=None;self.connection=None;self.marker=False
    def connect(self,handler):
        self.token+=1; self.handler=(self.token,handler)
        if not self.registrations: self.registrations+=1
        return self.token
    def disconnect(self,token):
        if self.handler and self.handler[0]==token: self.handler=None
    def delivered_on_main(self):
        if self.handler: self.handler[1]()

class Scene:
    def __init__(self,wake): self.wake=wake;self.generation=0;self.active=False;self.scene=None;self.token=None;self.connection=None;self.hits=[];self.nc=[]
    def disconnect(self,scene):
        if self.scene!=scene: return
        if self.wake.connection is self.connection: self.wake.connection=None
        self.connection=None;self.generation+=1;self.scene=None;self.nc=[]
        if self.token: self.wake.disconnect(self.token)
    def connect(self,scene):
        if self.scene is not None: self.disconnect(self.scene)
        self.generation+=1;self.scene=scene;generation=self.generation;self.connection=object();self.wake.connection=self.connection
        def handler():
            if self.scene is not None and generation==self.generation and self.wake.connection is self.connection:self.hits.append(scene)
        self.nc=[handler]*4
        self.token=self.wake.connect(handler)
        return handler,self.token
    def consume(self,cold=False):
        if self.scene is not None and self.connection is self.wake.connection and (cold or self.active) and self.wake.marker:
            self.wake.marker=False;self.hits.append(self.scene)
    def delayed_release(self,connection):
        if self.wake.connection is connection:self.wake.connection=None

class SceneObserverContract(unittest.TestCase):
    def test_process_ck_and_scene_tokens(self):
        self.assertEqual(SCENE.count('forName: Notification.Name.CKAccountChanged'),1)
        ck=part(SCENE,'private static let iCloudAccountChangedObserver','private weak var observedScene')
        for call in ('invalidateICloudRuns()','dropAllICloudTransports()','kickForCurrentUser()'):
            self.assertEqual(ck.count(call),1)
        self.assertIn('_ = Self.iCloudAccountChangedObserver',SCENE)
        observe=part(SCENE,'private func observeSceneNotification','func sceneDidDisconnect')
        self.assertIn('isCurrentSceneObservation(generation)',observe)
        self.assertIn('sceneNotificationTokens.append(token)',observe)
        self.assertEqual(SCENE.count('observeSceneNotification('),9) # helper + five existing + three age sites
        age=part(SCENE,'private func observeAgeHost','private func endAgeForeground')
        self.assertEqual(age.count('observeSceneNotification('),3)
        self.assertEqual(age.count('generation: generation'),3)
        self.assertIn('guard let coordinator = Self.ageCoordinator else { return }',age)
        remove=part(SCENE,'private func removeSceneObservers','private func beginSceneObservation')
        for phrase in ('sceneObservationGeneration &+= 1','observedScene = nil','removeObserver($0)',
                       'sceneNotificationTokens.removeAll()','BearyQuickWriteRequest.stopObservingDarwin(token: token)',
                       'BearyCaptureRequest.stopObservingDarwin(token: token)'):
            self.assertIn(phrase,remove)
        self.assertIn('guard observedScene === scene',SCENE)
        self.assertIn('let observationGeneration = beginSceneObservation(scene)',SCENE)
        self.assertIn('deinit {',SCENE)
    def test_darwin_single_stable_pointer_and_latest_main_handler(self):
        helper=part(CAP,'final class BearyDarwinWakeObserver','enum BearyCaptureRequest')
        self.assertEqual(helper.count('CFNotificationCenterAddObserver('),1)
        self.assertLess(helper.index('guard !registered'),helper.index('CFNotificationCenterAddObserver('))
        self.assertIn('Unmanaged.passUnretained(self).toOpaque()',helper)
        self.assertIn('DispatchQueue.main.async { observer.handler?.onMark() }',helper)
        self.assertIn('guard handler?.token == token',helper)
        self.assertIn('handler = nil',helper)
        self.assertEqual(helper.count('dispatchPrecondition(condition: .onQueue(.main))'),2)
        for src in (CAP,QUICK):
            self.assertIn('private static let darwinObserver = BearyDarwinWakeObserver(name: darwinName)',src)
            self.assertNotIn('DarwinObserverBox',src)
        self.assertNotIn('CFNotificationCenterAddObserver(',QUICK)
        self.assertGreaterEqual(SCENE.count('self.isCurrentSceneObservation(observationGeneration)'),3)
        self.assertIn('UIApplication.shared.applicationState == .active',SCENE)
    def test_reconnect_and_delayed_callbacks_are_idempotent(self):
        wake=Wake(); s=Scene(wake); old,old_token=s.connect('first'); old()
        s.disconnect('first'); old(); wake.delivered_on_main()
        self.assertEqual(s.hits,['first'])
        new,new_token=s.connect('second'); old(); wake.disconnect(old_token); wake.delivered_on_main()
        self.assertEqual(s.hits,['first','second']); self.assertNotEqual(old_token,new_token)
        for n in range(4):
            old_handler,old_id=s.connect(str(n)); s.disconnect(str(n)); old_handler(); wake.disconnect(old_id)
        self.assertEqual(wake.registrations,1); self.assertEqual(s.nc,[])
    def test_old_scene_deinit_does_not_clear_new_scene_handler(self):
        wake=Wake(); first=Scene(wake); second=Scene(wake)
        old,token=first.connect('old'); first.disconnect('old')
        new,new_token=second.connect('new'); wake.disconnect(token); old(); wake.delivered_on_main()
        self.assertEqual(first.hits,[]); self.assertEqual(second.hits,['new'])
        self.assertEqual(wake.registrations,1); self.assertNotEqual(token,new_token)
    def test_replacement_connects_before_predecessor_disconnect(self):
        wake=Wake(); first=Scene(wake); second=Scene(wake)
        old,old_token=first.connect('old'); first.active=True; old_connection=first.connection
        new,new_token=second.connect('new'); wake.marker=True
        old(); first.consume(); second.consume() # latest scene still inactive
        self.assertTrue(wake.marker); self.assertEqual(first.hits,[]); self.assertEqual(second.hits,[])
        first.disconnect('old'); first.delayed_release(old_connection); wake.disconnect(old_token)
        self.assertIs(wake.connection,second.connection); self.assertEqual(wake.registrations,1)
        second.active=True;second.consume();wake.delivered_on_main()
        self.assertFalse(wake.marker); self.assertEqual(second.hits,['new','new'])
        wake.marker=True;second.active=False;second.consume(cold=True)
        self.assertFalse(wake.marker);self.assertEqual(second.hits[-1],'new')
    def test_real_marker_admission_and_current_token_fence(self):
        gate=part(SCENE,'private func isCurrentSceneObservation','private func observeSceneNotification')
        for phrase in ('Self.currentSceneConnection == connection','Self.currentSceneConnection = connection','if currentSceneConnection == connection','observedScene?.activationState == .foregroundActive','UIApplication.shared.applicationState == .active'):
            self.assertIn(phrase,gate)
        for name,end,operation in (('consumeQuickWriteRequest','// MARK: - 长按','consumeIfFresh()'),('consumeCaptureRequest','/// 分享','consumeIfFresh()'),('drainCaptureQueue','// UNUserNotificationCenterDelegate','pendingCount()')):
            source=part(SCENE,'private func '+name,end)
            self.assertLess(source.index('mayConsumeSceneRequest(coldStart: coldStart)'),source.index(operation))
            self.assertEqual(SCENE.count(name+'(coldStart: true)'),1)
        self.assertIn('SceneDelegate.releaseSceneConnection(connection)',SCENE)
    def test_shared_target_membership(self):
        proj=(ROOT/'ios/App/App.xcodeproj/project.pbxproj').read_text()
        blocks=proj.split('/* Begin PBXSourcesBuildPhase section */',1)[1].split('/* End PBXSourcesBuildPhase section */',1)[0].split('files = (')
        shared=[b for b in blocks if 'BearyQuickWriteIntent.swift in Sources */,' in b]
        self.assertEqual(len(shared),2)
        self.assertTrue(all('BearyCaptureQueue.swift in Sources */,' in b for b in shared))
        info=(APP/'Info.plist').read_text()
        self.assertIn('<key>UIApplicationSupportsMultipleScenes</key>\n\t\t<false/>',info)

if __name__=='__main__': unittest.main()
