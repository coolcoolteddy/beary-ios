"""Source contracts and synthetic bounds only, without UIKit or diary access."""
from pathlib import Path
import re

app = Path(__file__).resolve().parents[1] / "ios/App/App"
batch = (app / "BearyBatchSelect.swift").read_text(encoding="utf8")
trash = (app / "BearyTrashBatchSelect.swift").read_text(encoding="utf8")
assert "controller.installEntryGesture()" in trash
assert "activate(preselecting: entryId)" in batch and "buildOverlay(in: host.view)" in batch
assert "countPillHost.isHidden = true" in batch
assert "countPill.accessibilityLabel = countPill.text" in batch
assert "layer.cornerRadius = min(bounds.width, bounds.height) / 2" in batch
assert "countPillHost.layer.cornerRadius" not in batch
assert "countPill.setContentCompressionResistancePriority(.required, for: .vertical)" in batch
assert "countPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)" in batch
for edge, token in (("leading", "md"), ("trailing", "-md"), ("top", "xs"), ("bottom", "-xs")):
    sign = "-" if token.startswith("-") else ""
    assert (f"countPill.{edge}Anchor.constraint(equalTo: countPillHost.{edge}Anchor, "
            f"constant: {sign}BearySpace.{token.lstrip('-')})") in batch
assert "countPillHost.trailingAnchor.constraint(lessThanOrEqualTo:" in batch
assert "selectAllButton.widthAnchor.constraint(equalToConstant: 44)" in batch
assert "cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)" in batch

colors = (app / "BearyColors.swift").read_text(encoding="utf8").split("enum BearySpace {")[1]
xs, sm, md, lg = [int(re.search(rf"static let {key}: CGFloat = (\d+)", colors)[1])
                  for key in ("xs", "sm", "md", "lg")]
# Simulated line heights and four-digit localized text widths, not font measurements.
for width in (320, 375, 568, 834, 1194):
    for line, text, done in ((16, 88, 44), (35, 189, 76), (52, 285, 116)):
        available = width - 2 * lg - 2 * sm - 44 - done
        pill = min(available, max(76, text + 2 * md))
        height = max(28, line + 2 * xs)
        assert pill >= max(76, height) and pill - 2 * md > 0
        assert lg + pill + sm <= width - lg - done - sm - 44
        assert height >= line + 8 and md >= 12
print("PASS count pill source and 15 synthetic layouts")
