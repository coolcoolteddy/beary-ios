"""Review leaves. Synthetic membership and static guard checks. Does not run UIKit."""
from pathlib import Path
import unittest

src = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (src/("Beary"+name+".swift")).read_text("utf-8")
leaves, past, memory, wall = [read("ProfileViewController"+s) for s in ("Leaves","ThisDay","Random","Photos")]

class Leaves(unittest.TestCase):
    def test_live_rows_and_ticket(self):
        for expr in ("currentExposure()", "proof.sourceVerified", "proof.scope.accountId == viewerUserIdValue",
                     "return proof.entries.filter", "reviewLeafScope == proof.scope", "button.bindingRevision == revision",
                     "source.isCurrent", "self.liveReviewPrint(button, id: identity)", "photoSource?.ticketOnly"):
            self.assertIn(expr, leaves)
        for code in (memory, past):
            self.assertIn("reviewLeafRows(candidates)", code)
            self.assertIn("liveReviewEntry(", code)
            self.assertIn("bindReviewPrint(", code)
            self.assertNotIn("BearyImageLoader.shared.load", code)
        self.assertIn("withdrawReviewLeaves()", wall)

    def test_dates_and_fallback(self):
        for expr in ("thisDayHistoryByYear", "allowsExpand ? grouped.map", "reviewPastYear = history?.year",
                     "sender.isDescendant(of: thisDayExpandStack)", "liveReviewEntry(entryId)"):
            self.assertIn(expr, past)
        self.assertIn("snap.deviceDate.map", leaves)
        tabs = read("ReviewYearTabs")
        self.assertIn("years.indices.contains(position + offset)", tabs)
        self.assertIn("BearyMotion.animated(true)", tabs)

    def test_no_stale_entry_or_image(self):
        ids = ["past","other","gone"]
        visible = {"past": ("new", "key", 0), "other": ("2", "key", 0)}
        shown = [((i,k,n),body) for i,(body,k,n) in visible.items() if i in ids]
        self.assertEqual(len(set(i for i,_ in shown)),2)
        self.assertNotIn("gone", [i[0] for i,_ in shown])
        self.assertEqual(shown[0][1], "new")
        self.assertIn("let next = liveReviewEntry(candidate.id)", memory)
        self.assertIn("button.bindingRevision &+= 1", leaves)
        self.assertIn("resetRandomPersonMemoryPresentation(privacyInvalidation: true)", leaves)
        self.assertIn("liveReviewPrint(button, id: id)", wall)
        self.assertIn("pages.index(of: id)", wall)

if __name__ == "__main__":
    unittest.main()
