#!/usr/bin/env python3
from pathlib import Path
s = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyComposerText.swift').read_text()
part = s.split('func didLongPressImageItem',1)[1].split('func openCropEditorForImageItem',1)[0]
assert 'let liftScale: CGFloat = reduceMotion ? 1 : 1.06' in part
assert part.count('if reduceMotion {') == 3
assert part.count('UIView.performWithoutAnimation') == 3
assert part.count('scaledBy(x: liftScale, y: liftScale)') == 2
assert part.count('UIView.animate(withDuration: BearyMotion.micro') == 3
assert part.count('scheduleDraftSave()') == 1
assert 'imageItems = reordered' in part
print('image reorder Reduce Motion source contract passed')
