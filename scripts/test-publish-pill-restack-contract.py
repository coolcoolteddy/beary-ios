#!/usr/bin/env python3
from pathlib import Path
s = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyToast.swift').read_text()
install = s.split('func installFloating(',1)[1].split('func bindKeyboardAvoidance(',1)[0]
assert 'self.bottomConstraint = bottom' in install
assert 'floatingContainer = container' in install
assert 'baseBottomConstant = bottomConstant' in install
apply = s.split('func applyKeyboardAvoidance()',1)[1].split('func moveBottom',1)[0]
assert 'constraint.constant = constant' in apply
move = s.split('func moveBottom',1)[1].split('var floatingCornerRadius',1)[0]
assert 'baseBottomConstant = constant' in move and 'applyKeyboardAvoidance()' in move
pill = s.split('let pill = BearyPublishPillView()',1)[1].split('return pill',1)[0]
assert 'pill.installFloating(in: container, bottomConstant: pillConstant)' in pill
assert 'bindKeyboardAvoidance' not in pill
print('publish pill restack source contract passed')
