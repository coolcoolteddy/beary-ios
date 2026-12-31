#!/usr/bin/env python3
"""Source and catalog guard for the annual reader. Run from any working directory."""
from pathlib import Path
from datetime import datetime
from zoneinfo import ZoneInfo
import json, re, collections
root=Path(__file__).resolve().parents[1]
app=root/'ios/App/App'
read=lambda name:(app/('BearyAnnual'+name+'.swift')).read_text('utf8')
copy=read('Copy'); catalog=json.loads((app/'Localizable.xcstrings').read_text('utf8'))
assert catalog['sourceLanguage']=='zh-Hans'
keys=dict(re.findall(r'case (\w+) = "([\w.]+)"',copy))
assert len(keys)==len(set(keys.values())) and len(keys)>=140
assert {k for k in keys.values() if k.startswith('annual_report.album.')}=={k for k in catalog['strings'] if k.startswith('annual_report.album.')}
strings={}
for name,key in keys.items():
    item=catalog['strings'][key]['localizations']; signatures=[];strings[name]={}
    for locale in ('en','zh-Hans'):
        unit=item[locale]['stringUnit'];value=unit['value'];strings[name][locale]=value
        assert unit['state']=='translated' and value and not re.search(r'\.\.\.|…',value),(key,value)
        if locale=='en':assert not re.search('[\u3400-\u9fff]',value),key
        markers=re.findall(r'%(?:(\d+)\$)?@',value)
        signature=sorted(int(pos or i+1) for i,pos in enumerate(markers))
        assert signature==list(range(1,len(markers)+1)) and len(signature)==value.count('%'),(key,locale)
        signatures.append(signature)
    assert signatures[0]==signatures[1],key
    if name.endswith('One') and name[:-3] in strings:
        assert strings[name]['zh-Hans']==strings[name[:-3]]['zh-Hans']
        assert strings[name]['en']!=strings[name[:-3]]['en']
for name in ('Album','Actions','Paper','Reader','Scenes','Spreads','Turn','Copy'):
    source=read(name)
    for i,line in enumerate(source.splitlines(),1):
        for lit in re.findall(r'"([^"\n]*)"',line.split('//')[0]):
            assert not re.search('[\u3400-\u9fff]',lit),(name,i,lit)
            assert not re.search(r'[a-zA-Z]+ [a-zA-Z]+',lit) or lit=='Annual report',(name,i,lit)
assert 'BearyLanguageResolver.currentSelection' in copy and 'NSLocalizedString' in copy
assert 'DateFormatter' in copy and 'setLocalizedDateFormatFromTemplate' in copy
assert 'locale: locale' in copy and '.number.locale(locale)' in copy
for n in ['entries','days','times','longest','annual','photoTotal','city','wordUnit','seeAll']:
    for count in [0,1,2,194,4551]:
        s=strings[n+('One' if count==1 else '')]['en'].replace('%@',format(count,','))
        assert s and '%' not in s and '…' not in s
r=read('Reader');turn=read('Turn');scenes=read('Scenes');spreads=read('Spreads');actions=read('Actions')
assert 'UIAccessibility.isReduceMotionEnabled' in r and 'UIAccessibility.isVoiceOverRunning' in r
assert 'UIFont.preferredFont(forTextStyle:row.style)' in actions and 'AnnualCopy.current(.page' in actions
assert 't<0.218 ? copyText.time(a.peakHour) : row.time' in turn and 'timeLabel(c.time(a.peakHour),0)' in spreads
assert turn.count('timeLabel(value,q)')==1 and 'fade(0,0.21)' in turn and 'shared:part != nil' in turn
assert 'AnnualCopy.current.total(characters)' in actions and 'AnnualCopy.current(.exportTotals' in actions
assert 'leaders.count==1' in scenes and 'value==peak ?' in spreads
assert 'AnnualCopy.current(.retry)' in actions and 'copyText(.missing)' in read('Paper')
assert 'row.diaryCalendar' in read('Album') and 'isContentExposable' in read('Album')
for key in ['annual_report.share_fallback','annual_report.share_fallback_past']:
    for locale in ['en','zh-Hans']:
        f=catalog['strings'][key]['localizations'][locale]['stringUnit']['value']
        assert f.count('%d')==3 and '2026' in (f%(2026,16,16))
for zone in ['Asia/Shanghai','America/Los_Angeles']:
    for stamp in ['2026-12-31T15:59:00+00:00','2026-12-31T16:01:00+00:00']:
        dt=datetime.fromisoformat(stamp).astimezone(ZoneInfo(zone))
        assert dt.month in (1,12) and dt.year-int(dt.month==1)==2026
        print(zone,dt.isoformat(),'expected report 2026')
core=(app.parent/'BearyCoreTests/BearyAnnualCopyTests.swift').read_text('utf8')
ui=(app.parent/'BearyScreenshotTests/BearyScreenshotTests.swift').read_text('utf8')
assert 'canImport' not in core and '@testable import App' not in core and 'AnnualReportFillLogic.seasonYear' in core
assert all(q in ui for q in ['test58AnnualReportRetiredRoute','test25YearReviewRetiredRoute',
                              'testAnnualRetiredFromOrdinaryReview','testAnnualRetiredDespiteOldPreviewFlags'])
chrome=(app/'BearyChromePages.swift').read_text()
assert 'case .yearreview, .annualreport:' in chrome
assert 'func openYearReview(' not in (app/'BearyProfileViewControllerThisDay.swift').read_text()
assert 'annualReportForcePreview' not in ui
print('OK:',len(keys),'catalog bindings x 2 languages; source guards, count forms, transitions and UTC oracles. No native execution.')
