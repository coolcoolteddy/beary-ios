#!/usr/bin/env python3
from pathlib import Path
import json
r=Path(__file__).resolve().parents[1]/"ios/App/App"
vc=(r/"BearyFeedbackViewController.swift").read_text()
gate=(r/"BearyFeedbackExportAuthority.swift").read_text()
keys=json.loads((r/"Localizable.xcstrings").read_text())["strings"]
ordinary=vc.split("func proceedWithSubmit()",1)[1].split("func confirmPackageExport",1)[0]
mail=vc.split("func presentFeedbackComposer",1)[1].split("func presentLogOnlyComposer",1)[0]
share=vc.split("func presentNoMailShare",1)[1].split("func presentFeedbackComposer",1)[0]
assert "ensureZip(" not in ordinary and "zipReceipt" not in ordinary
assert "FeedbackSnapshot(body: body" in ordinary and "receipt: nil" in ordinary
hint=vc.split("func refreshSubmitHint()",1)[1].split("func diagnosticsToggleTapped()",1)[0]
assert "renderedOrdinaryOutlet = outlet" in hint
assert "guard outlet == .feedbackMail" in hint
assert ordinary.index("matchesRenderedOrdinary(renderedOrdinaryOutlet") < ordinary.index("delivery.begin(outlet: outlet")
mismatch=ordinary.split("matchesRenderedOrdinary(renderedOrdinaryOutlet",1)[1].split("let snapshot",1)[0]
assert "refreshSubmitHint()" in mismatch and "return" in mismatch and "delivery.begin(" not in mismatch
assert "snapshot.attachments" in mail and "snapshot.outgoingBody" in mail and "zipData" not in mail
assert "composer.setToRecipients([Self.recipient])" in mail
assert "snapshot.attachments" in share and "items: [Any] = [snapshot.outgoingBody]" in share and "zipReceipt" not in share
assert "attachmentGeneration == snapshot.attachmentGeneration" in share
assert "guard complete, !MFMailComposeViewController.canSendMail()" in share
assert "guard try Data(contentsOf: url) == attachment.data" in share
assert share.index("delivery.consume(ticket, outlet: .feedbackShare") < share.index("UIActivityViewController(activityItems: items")
confirm=vc.split("func confirmPackageExport",1)[1].split("func shareTapped",1)[0]
assert "receipt.manifest" in confirm and "zipReceipt == receipt" in confirm and "delivery.confirm(ticket, receipt: receipt" in confirm
assert "onDismissWithoutAction:" in confirm and confirm.count("delivery.cancel(ticket)") >= 3
diag=vc.split("func prepareConfirmedDiagnostics",1)[1].split("func playDenyShake",1)[0]
assert "receipt.verifies($0)" in diag and "receipt.verifies(try Data(contentsOf: url))" in diag
assert "self.zipReceipt == receipt" in diag and "self.delivery.pending == ticket" in diag
assert diag.index("consume(ticket, outlet: .diagnosticsMail") < diag.index("presentLogOnlyComposer(withZipData: verified")
assert diag.index("consume(ticket, outlet: .diagnosticsShare") < diag.index("UIActivityViewController(activityItems: [sharedFile]")
assert "canSendMail()" in diag and "presentNoMailShare" not in diag
assert "pending == ticket, ticket.outlet == outlet, ticket.owner == owner" in gate
assert "receipt == approvedReceipt" in gate and "receipt == nil, approvedReceipt == nil" in gate
assert "digest == Data(SHA256.hash(data: data))" in gate
assert "contextLine: BearyFeedbackPackage.contextLine()" in ordinary
assert "var outgoingBody: String { body + \"\\n\\n\" + contextLine }" in vc
assert "pendingSubmitAfterAttachments" not in vc
assert "日志包一起分享" not in keys["feedback.hint_no_mail"]["localizations"]["zh-Hans"]["stringUnit"]["value"]
assert "另行确认" in keys["feedback.send_help"]["localizations"]["zh-Hans"]["stringUnit"]["value"]
assert "版本与系统信息" in keys["feedback.send_help"]["localizations"]["zh-Hans"]["stringUnit"]["value"]
assert "版本与系统信息" in keys["feedback.hint_no_mail"]["localizations"]["zh-Hans"]["stringUnit"]["value"]
assert keys["feedback.context_line_format"]["localizations"]["zh-Hans"]["stringUnit"]["value"].count("%@") == 5
print("feedback immutable outlet, selected media, diagnostic receipt and copy contracts passed")
