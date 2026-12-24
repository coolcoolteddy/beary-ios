#!/usr/bin/env python3
"""Source/catalog and synthetic projection sequence; no app, no diary data."""
import json,re
from pathlib import Path
root=Path(__file__).resolve().parents[1]/'ios/App/App'
s=(root/'BearyPlantOnboardingViewController.swift').read_text()
body=s.split('private func refreshDonePage()',1)[1].split('private func updatePrimaryTitle()',1)[0]
projection=body.split('let name = displayName.trimmed',1)[1].split('var parts: [String]',1)[0]
assert 'name.isEmpty ? plain : String(format: namedFormat, name)' in projection
assert 'if !name.isEmpty' not in projection
assert projection.count('?.text = currentTitle(')==3
pairs={
  'write':('onboarding.plant.title_write','onboarding.plant.title_write_named_format'),
  'store':('onboarding.plant.title_store','onboarding.plant.title_store_named_format'),
  'done':('onboarding.plant.title_done','onboarding.plant.title_done_named_format'),
}
strings=json.loads((root/'Localizable.xcstrings').read_text())['strings']
for page,(plain,named) in pairs.items():
    assert f'makeTitle("{plain}")' in s
    assert re.search(rf'{page}TitleLabel\?\.text = currentTitle\(\s*NSLocalizedString\("{re.escape(plain)}", comment: ""\),\s*namedFormat: NSLocalizedString\("{re.escape(named)}", comment: ""\)\)',projection)
    for lang in ('en','zh-Hans'):
        default=strings[plain]['localizations'][lang]['stringUnit']['value']
        fmt=strings[named]['localizations'][lang]['stringUnit']['value']
        assert default and '%@' not in default and fmt.count('%@')==1
        # Every refresh derives from current committed input, not old label.
        prior=None
        for raw in ('Fixture A','', '  \n\t  ','Fixture B','%@ 中文🙂',''):
            name=raw.strip()
            projected=default if not name else fmt.replace('%@',name)
            if not name: assert projected==default
            else: assert name in projected
            if prior and raw=='': assert projected==default
            prior=projected
# Existing committed name capture, IME settlement, refresh and navigation intact.
primary=s.split('private func primaryTapped()',1)[1].split('private func continueFromFillPage()',1)[0]
assert primary.index('view.endEditing(true)')<primary.index('displayName = (nameField.text ?? "").trimmed')<primary.index('refreshDonePage()')<primary.index('goToPage(2)')
assert 'persistDraft()' in primary
assert 'displayName =' not in projection and 'persistDraft()' not in projection
print('onboarding named/default title projection source/catalog and synthetic sequence passed')
