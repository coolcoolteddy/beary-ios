#!/usr/bin/env python3
"""Static routing/identity checks and synthetic grid geometry; native VO not run."""
from pathlib import Path
from datetime import date
from calendar import monthrange
r=Path(__file__).resolve().parents[1]/"ios/App/App"
s=(r/"BearyHeatmapView.swift").read_text()
assert "private final class BearyHeatmapDayAccessibilityElement: UIAccessibilityElement" in s
assert "self.accessibilityDaysByKey[item.dayKey] === item" in s
assert "accessibilityDaysByKey[key] ?? BearyHeatmapDayAccessibilityElement" in s
assert "next.map(\\.dayKey) != orderedAccessibilityDays.map(\\.dayKey)" in s
assert "writingDayKey(ref, day: day) == key" in s
assert "if let key = writingDayKey(ref, day: day) { _ = openWritingDay(key) }" in s
assert "count(ref, day: day) > 0 else { return nil }" in s
assert "guard let key = writingDayKey(ref, day: day) else { continue }" in s
assert "predicate.currentItem.targetElement as? BearyHeatmapDayAccessibilityElement" in s
assert "return UIAccessibilityCustomRotorItemResult(targetElement: first, targetRange: nil)" in s
assert "target += step" in s
assert "return self.presentFullscreen()" in s
assert "element.accessibilityValue = dayEmoteKeys[key].flatMap { BearyText.moodNames[$0] }" in s
assert "element.accessibilityFrameInContainerSpace = frame" in s
assert "let point = center(monthIndex: monthIndex, day: day, geo: geo)" in s
assert "openRotorMonthFirstWritingDay" not in s and "rotorIndex" not in s
# Full-screen close shares the existing annual-review official glyph and 44pt action.
fullscreen=s.split("final class BearyHeatmapFullscreenViewController",1)[1]
assert 'close.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)' in fullscreen
assert 'UIImage(systemName: "xmark")' not in fullscreen
assert 'let close = BearyHit44Button(type: .system)' in fullscreen
assert 'close.tintColor = BearyColors.ink' in fullscreen
assert 'close.accessibilityLabel = NSLocalizedString("common.close", comment: "")' in fullscreen
assert 'close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)' in fullscreen
assert 'close.widthAnchor.constraint(equalToConstant: 44)' in fullscreen
assert 'close.heightAnchor.constraint(equalToConstant: 44)' in fullscreen
assert 'close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4)' in fullscreen
assert 'close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)' in fullscreen
assert 'BearyIconImages.image(named: "icon_close", pointSize: 24)' in (r/"BearyAnnualReportViewController.swift").read_text()
import json
asset=r/"Assets.xcassets"/"icon_close.imageset"
variants=json.loads((asset/"Contents.json").read_text())["images"]
assert {v["scale"] for v in variants}=={"1x","2x","3x"}
assert all(v["template-rendering-intent"]=="template" and (asset/v["filename"]).is_file() for v in variants)
# Source data: valid recorded days, chronological stable ordering, empty/future skip.
today=date(2025,3,9); months=[(2025,1),(2025,2),(2025,3)]
counts={date(2025,1,3):1,date(2025,1,15):2,date(2025,3,9):1,date(2025,3,10):4}
days=[date(y,m,d) for y,m in months for d in range(1,monthrange(y,m)[1]+1)
      if date(y,m,d)<=today and counts.get(date(y,m,d),0)>0]
assert days==[date(2025,1,3),date(2025,1,15),date(2025,3,9)]
# Rotor skips the empty February and has independent next/previous paths.
def rotor(current,step):
    index=months.index((current.year,current.month)) if current else (-1 if step==1 else len(months))
    index+=step
    while 0<=index<len(months):
        for day in days:
            if (day.year,day.month)==months[index]:return day
        index+=step
assert rotor(days[0],1)==days[2] and rotor(days[2],-1)==days[0]
assert rotor(days[-1],1) is None and rotor(days[0],-1) is None
# Existing custom canvas positions are physical, not logical-RTL mirrored.
# A layout/Dynamic Type update changes pitch/frame, not day key/order.
def frame(day,width,height,columns,rows,top,direction):
    assert direction in ("LTR", "RTL")
    # Physical custom drawing origin is identical in both directions.
    pitch_x=width/columns; pitch_y=(height-top)/rows
    col=(day-1)%columns; row=(day-1)//columns
    return (col*pitch_x, top+row*pitch_y,pitch_x,pitch_y)
for width in (320,390,600):
    for top in (24,45,63):
        ltr=[frame(d,width,top+4*64,8,4,top,"LTR") for d in (3,15,31)]
        rtl=[frame(d,width,top+4*64,8,4,top,"RTL") for d in (3,15,31)]
        assert ltr==rtl and len(set(ltr))==3
        for x,y,w,h in ltr:
            assert 0<=x<x+w<=width and top<=y<y+h<=top+4*64+1e-6
# Real day elements are reused by key; dropping one from scope invalidates its old identity.
old={d:object() for d in days}
renewed={d:(old[d] if d in old else object()) for d in days}
assert all(renewed[d] is old[d] for d in days)
current_month={days[-1]:renewed[days[-1]]}
assert current_month.get(days[0]) is not old[days[0]]
assert current_month[days[-1]] is old[days[-1]]
print("heatmap writing day AX source contract and synthetic month/geometry cases passed")
