#!/usr/bin/env python3
from pathlib import Path
s = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyComposerText.swift').read_text()
part = s.split('func didLongPressImageItem',1)[1].split('func openCropEditorForImageItem',1)[0]
assert 'let liftScale: CGFloat = reduceMotion ? 1 : 1.06' in part
finish = s.split('private func finishImageReorder',1)[1].split('/// 图片长按拖动排序',1)[0]
assert part.count('if reduceMotion {') == 2
assert 'else if UIAccessibility.isReduceMotionEnabled {' in finish
assert part.count('UIView.performWithoutAnimation') == 2
assert finish.count('UIView.performWithoutAnimation') == 2  # cancellation rollback + reduced-motion final commit
assert part.count('scaledBy(x: liftScale, y: liftScale)') == 2
assert part.count('UIView.animate(withDuration: BearyMotion.micro') == 2
assert finish.count('UIView.animate(withDuration: BearyMotion.micro') == 1
assert 'scheduleDraftSave()' not in part
assert finish.count('scheduleDraftSave()') == 1 and 'if committed { scheduleDraftSave() }' in finish
assert 'imageItems = reordered' not in part and 'imageItems = reordered' in finish
print('image reorder Reduce Motion source contract passed')
