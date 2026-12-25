#!/usr/bin/env python3
"""Source/catalog contract; no app, no diary data.

Four-step onboarding titles are static localized strings: the name is
optional input on the welcome page and is never projected into a page
title, so clearing it cannot leave a stale personalized title behind
(the failure the previous named/default projection guarded against).
"""
import json
from pathlib import Path
root=Path(__file__).resolve().parents[1]/'ios/App/App'
s=(root/'BearyPlantOnboardingViewController.swift').read_text()
# No named-format title projection remains anywhere in the controller.
for named in ('title_write_named_format','title_store_named_format','title_done_named_format'):
    assert named not in s, named
assert 'currentTitle(' not in s
# Static titles: write/store built once, done re-derived from entry state.
assert 'makeTitle("onboarding.plant.title_write")' in s
assert 'makeTitle("onboarding.plant.title_store_v2")' in s
done=s.split('private func refreshDonePage()',1)[1].split('private func updatePrimaryTitle()',1)[0]
assert '"onboarding.plant.title_done_saved_v2"' in done
assert '"onboarding.plant.title_done_empty_v2"' in done
assert 'displayName' not in done
strings=json.loads((root/'Localizable.xcstrings').read_text())['strings']
for key in ('onboarding.plant.title_write','onboarding.plant.title_store_v2',
            'onboarding.plant.title_done_saved_v2','onboarding.plant.title_done_empty_v2'):
    for lang in ('en','zh-Hans'):
        value=strings[key]['localizations'][lang]['stringUnit']['value']
        assert value and '%@' not in value, (key,lang)
# Committed-name capture stays: trimmed name field text is what persists.
assert 'displayName = (nameField.text ?? "").trimmed' in s
print('onboarding static-title (no stale personalized title) source/catalog contract passed')
