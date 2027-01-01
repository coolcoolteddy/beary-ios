#!/usr/bin/env python3
"""Fast source-wiring contract for existing Beary UIKit settings/paper entry points.

This is intentionally not a Swift type checker or UI test. Inspect only named
production functions and actual token sequences, ignoring comments/whitespace.
When refactoring a route, update this contract alongside its native acceptance.
"""
from pathlib import Path
import re
import sys

APP = Path(__file__).resolve().parent.parent / "ios/App/App"
TOKEN = re.compile(r'[A-Za-z_][A-Za-z_0-9]*|[0-9]+|[^\s]')
ERRORS = []


def tokens(source):
    """Read Swift tokens; block comments nest, line comments and strings don't count as code."""
    out = []
    i = 0
    while i < len(source):
        if source[i].isspace():
            i += 1
        elif source.startswith("//", i):
            e = source.find("\n", i)
            i = len(source) if e < 0 else e + 1
        elif source.startswith("/*", i):
            depth = 1
            i += 2
            while i < len(source) and depth:
                if source.startswith("/*", i):
                    depth += 1
                    i += 2
                elif source.startswith("*/", i):
                    depth -= 1
                    i += 2
                else:
                    i += 1
        elif source[i] == '"':
            start = i
            quote = '"""' if source.startswith('"""', i) else '"'
            i += len(quote)
            while i < len(source):
                if source.startswith(quote, i):
                    i += len(quote)
                    break
                if source[i] == "\\":
                    i += 2
                else:
                    i += 1
            out.append(source[start:i])
        else:
            match = TOKEN.match(source, i)
            out.append(match[0])
            i = match.end()
    return out


def locate(haystack, needle, start=0):
    for i in range(start, len(haystack) - len(needle) + 1):
        if haystack[i:i + len(needle)] == needle:
            return i
    return -1


def end_of(ts, offset):
    pairs = {"(": ")", "[": "]", "{": "}"}
    stack = []
    for i in range(offset, len(ts)):
        tok = ts[i]
        if tok in pairs:
            stack.append(pairs[tok])
        elif stack and tok == stack[-1]:
            stack.pop()
            if not stack:
                return i
    raise ValueError("Unbalanced Swift declaration")


def read(name):
    return tokens((APP / name).read_text(encoding="utf-8"))


def block(ts, declaration):
    start = locate(ts, tokens(declaration))
    if start < 0:
        ERRORS.append(f"Missing production declaration: {declaration}")
        return []
    try:
        opening = ts.index("{", start)
        return ts[opening + 1:end_of(ts, opening)]
    except ValueError:
        ERRORS.append(f"Cannot identify production body: {declaration}")
        return []


def need(ts, code, label):
    index = locate(ts, tokens(code))
    if index < 0:
        ERRORS.append(f"{label}: missing {code}")
    return index


def group_members(body, group_name):
    head = f"let {group_name} = BearySettingsUI.makeGroupCard("
    start = need(body, head, f"Settings {group_name} card construction")
    if start < 0:
        return []
    opening = start + len(tokens(head)) - 1
    args = body[opening + 1:end_of(body, opening)]
    rows = need(args, "rows:", f"Settings {group_name} rows argument") + 2
    if rows < 2 or rows >= len(args):
        return []
    if args[rows] == "[":
        return args[rows + 1:end_of(args, rows)]
    name = args[rows]
    before = body[:start]
    array = locate(before, tokens(f"{name}: [UIView] = ["))
    if array < 0:
        ERRORS.append(f"Settings {group_name}: cannot trace rows {name}")
        return []
    opening = array + len(tokens(f"{name}: [UIView] = [")) - 1
    members = before[opening + 1:end_of(before, opening)]
    call = tokens(f"{name}.append(")
    pos = locate(before, call, opening)
    while pos >= 0:
        first = pos + len(call) - 1
        last = end_of(before, first)
        members += before[first + 1:last]
        pos = locate(before, call, last + 1)
    return members


def check_button(group, members, name, selector):
    lhs = f"let {name}Button = BearySettingsUI.makeCoverButton("
    start = need(group, lhs, f"Settings {name}")
    if start >= 0:
        opening = start + len(tokens(lhs)) - 1
        try:
            args = group[opening + 1:end_of(group, opening)]
            need(args, f"target: self, action: #selector({selector})", f"Settings {name} actual target")
        except ValueError:
            ERRORS.append(f"Settings {name}: invalid factory invocation")
    route = f"makeSettingsTappableRow(content: {name}Content, button: {name}Button)"
    need(group, route, f"Settings {name} cover is attached to its row")
    if locate(members, tokens(route)) < 0:
        alias = f"let {name}Row = " + route
        need(group, alias, f"Settings {name} named row")
        need(members, f"{name}Row", f"Settings {name} included in mounted group")


def main():
    today = read("BearyToday.swift")
    need(block(today, "func ensureToday("), "page.settings = { [weak self] in self?.presentSettings() }",
         "Today settings action resolves to the real presenter")
    need(block(today, "func viewDidLoad("),
         "paper.profile.addAction(UIAction { [weak self] _ in self?.settings?() }, for: .touchUpInside)",
         "Today avatar target")
    chrome = read("BearyChromeLoginGate.swift")
    need(block(chrome, "func presentSettings("), "presentSettingsNow(fromDrawer: false)",
         "Settings ordinary entry")
    presenter = block(chrome, "func presentSettingsNow(")
    need(presenter, "let vc = BearySettingsViewController()", "Actual Settings controller")
    need(presenter, "topmostViewController().present(vc,", "Settings controller presented")

    paper = block(read("TodayPaper.swift"), "init(frame:")
    need(paper, "UIStackView(arrangedSubviews: [title, profile])", "Avatar is in visible header")
    need(paper, "picture.isUserInteractionEnabled = false", "Scenery must not steal touch")
    need(paper, "boundary.addTarget(self, action: #selector(openPostcard), for: .touchUpInside)", "Landscape frame opens the card")
    source = read("TodayPaper.swift")
    need(source, "private let boundary = UIControl()", "Scenery owns its own accessible control")
    need(block(source, "func openPostcard("), "card.reveal()", "Real postcard presentation")
    need(source, "picture.displayedScene", "Only loaded scenery opens a postcard")
    need(source, "pendingUpdate = (now, timeZone)", "Keep current scene while reading")
    need(paper, "note.isUserInteractionEnabled = false", "Paper decoration must not steal touch")
    decorations = read("BearyPaperDecorations.swift")
    need(block(decorations, "init(page:"), "edge.isUserInteractionEnabled = false", "Bookmark decorative edge")
    need(block(decorations, "func apply(seed:"), "texture.isUserInteractionEnabled = false", "Grain overlay")
    need(block(decorations, "func install(in host:"), "sheet.isUserInteractionEnabled = false", "Paper surface overlay")

    actions = block(read("BearySettingsViewControllerActions.swift"), "func install(in controller:")
    need(actions, "underline.isUserInteractionEnabled = false", "Nickname underline is decoration")
    for button, selector in [("edit", "editIdentity(_:event:)"), ("back", "requestBack"), ("done", "finish")]:
        need(actions, f"{button}.addTarget(self, action: #selector({selector}), for: .touchUpInside)",
             f"Settings identity {button} target")
    need(actions, 'edit.accessibilityIdentifier = "settings.identity"', "Identity UI entry marker")

    layout = read("BearySettingsViewControllerLayout.swift")
    root = block(layout, "func buildLayout(")
    need(root, "identityHeader.install(in: self)", "Identity installs real target")
    # A failed identity fetch must leave independently usable settings reachable.
    # Its retry affordance takes normal layout space instead of covering rows.
    need(root, "contentStack.addArrangedSubview(failureStateView)", "Settings failure/retry is inline")
    if locate(root, tokens("view.addSubview(failureStateView)")) >= 0:
        ERRORS.append("Settings failure state must not cover independent settings rows")
    groups = [
        (layout, "buildPlusSection", "plusWrap", "plusGroup",
         [("plusEntry", "openPlusPage")]),
        (layout, "buildStorageDataSection", "storageDataWrap", "group",
         [("sync", "openSyncSettingsPage"), ("storage", "openStorageSettingsPage"),
          ("importExport", "openImportExportPage")]),
        (layout, "buildPrivacySecuritySection", "accountSecurityWrap", "group",
         [("privacy", "openPrivacySettingsPage"), ("security", "openSecuritySettingsPage")]),
    ]
    general = read("BearySettingsViewControllerGeneral.swift")
    groups += [
        (general, "buildGeneralSection", "generalNotifyWrap", "group",
         [("editor", "openEditorSettingsPage"), ("notification", "openNotificationSettingsPage"),
          ("language", "openLanguageSettingsPage")]),
        (general, "buildPersonalizeSection", "personalizeWrap", "group",
         [("theme", "openThemeSettingsPage"), ("imageLayout", "imageLayoutRowTapped"),
          ("week", "weekStartTapped"), ("quality", "uploadQualityRowTapped")]),
        (read("BearySettingsViewControllerFeedback.swift"), "buildDataFeedbackSection", "dataFeedbackWrap", "group",
         [("wish", "openWishWallPage"), ("faq", "openFAQPage"), ("about", "openAboutPage")]),
    ]
    for source, builder, wrapper, group_name, entries in groups:
        need(root, f"{builder}()", f"Settings {wrapper} built")
        need(root, f"contentStack.addArrangedSubview({wrapper})", f"Settings {wrapper} visible group")
        body = block(source, f"func {builder}(")
        need(body, f"{wrapper}.addArrangedSubview({group_name}.card)", f"Settings {wrapper} mounted")
        members = group_members(body, group_name)
        for name, selector in entries:
            check_button(body, members, name, selector)

    need(block(general, "func makeSettingsTappableRow("),
         "BearySettingsUI.makeTappableRow(content: content, button: button, pressStyle: .rowGesture)",
         "Actual reusable content and button wrapper")
    ui = read("BearySettingsUI.swift")
    need(block(ui, "func makeCoverButton("),
         "button.addTarget(target, action: action, for: .touchUpInside)", "Coverage button action exists")
    tappable = block(ui, "func makeTappableRow(content: UIView, button: UIButton")
    content = need(tappable, "wrap.addSubview(content)", "Content is mounted")
    button = need(tappable, "wrap.addSubview(button)", "Button is mounted")
    if min(content, button) >= 0 and button <= content:
        ERRORS.append("Settings overlay button must be above row content")
    for edge in ("top", "leading", "trailing", "bottom"):
        need(tappable, f"button.{edge}Anchor.constraint(equalTo: wrap.{edge}Anchor)",
             "Button covers whole interactive row")

    if ERRORS:
        print("\n".join(ERRORS), file=sys.stderr)
        raise SystemExit(1)
    print("Settings/paper source wiring contract passed; native UI remains independently required.")


if __name__ == "__main__":
    main()
