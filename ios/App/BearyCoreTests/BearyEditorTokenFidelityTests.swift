import XCTest

/// 编辑器记号口径契约：实时编辑种子/本地差分/远端回填与模板套用都走
/// [mood:]/[gif:] 记号形态，记号转附件后在编辑器里只占 1 格。光标在
/// 两种形态间换算必须往返一致，否则回填后光标落点错位、差分把记号
/// 当普通文字逐字删改。BearyText/编辑器 VC 不进测试 target，这里锁
/// 纯逻辑层 BearyInlineToken 的换算口径（调用方传入的 collapses 与
/// inlineAttributedText 的转附件判定同口径）。
final class BearyEditorTokenFidelityTests: XCTestCase {

    /// 与编辑器同口径的转附件判定替身：已知心情 key 与已登记 GIF 转，
    /// 未知记号留原文。
    private func collapses(_ token: String) -> Bool {
        token == "[mood:happy]" || token == "[gif:abc123]"
    }

    func testTokenRangesFindMoodAndGif() {
        let text = "a[mood:happy]b[gif:abc123]c"
        let ranges = BearyInlineToken.utf16Ranges(in: text)
        XCTAssertEqual(ranges, [
            NSRange(location: 1, length: 12),
            NSRange(location: 14, length: 12),
        ])
    }

    func testEditorOffsetCollapsesTokensToOneCell() {
        // 记号形态: a + [mood:happy](12) + b + [gif:abc123](12) + c = 27
        // 编辑器形态: a + 附件 + b + 附件 + c = 5
        let text = "a[mood:happy]b[gif:abc123]c"
        let cases: [(token: Int, editor: Int)] = [
            (0, 0), (1, 1), (13, 2), (14, 3), (26, 4), (27, 5),
        ]
        for item in cases {
            XCTAssertEqual(
                BearyInlineToken.editorUTF16Offset(
                    forTokenUTF16Offset: item.token, in: text, collapses: collapses),
                item.editor, "token offset \(item.token)")
        }
    }

    func testEditorOffsetInsideTokenSnapsAfterAttachment() {
        let text = "a[mood:happy]b"
        // 记号内部任意偏移都吸附到附件之后，不把光标放进附件内部。
        for offset in 2..<13 {
            XCTAssertEqual(
                BearyInlineToken.editorUTF16Offset(
                    forTokenUTF16Offset: offset, in: text, collapses: collapses),
                2, "token offset \(offset)")
        }
    }

    func testTokenOffsetExpandsAttachmentCell() {
        let text = "a[mood:happy]b[gif:abc123]c"
        let cases: [(editor: Int, token: Int)] = [
            (0, 0), (1, 1), (2, 13), (3, 14), (4, 26), (5, 27),
        ]
        for item in cases {
            XCTAssertEqual(
                BearyInlineToken.tokenUTF16Offset(
                    forEditorUTF16Offset: item.editor, in: text, collapses: collapses),
                item.token, "editor offset \(item.editor)")
        }
    }

    func testOffsetRoundTripAtCellBoundaries() {
        let text = "hi [mood:happy] ok [gif:abc123]!"
        // 编辑器每个格位边界往返后不变（远端回填保留光标的前提）。
        let editorLength = BearyInlineToken.editorUTF16Offset(
            forTokenUTF16Offset: (text as NSString).length, in: text, collapses: collapses)
        for editorOffset in 0...editorLength {
            let tokenOffset = BearyInlineToken.tokenUTF16Offset(
                forEditorUTF16Offset: editorOffset, in: text, collapses: collapses)
            XCTAssertEqual(
                BearyInlineToken.editorUTF16Offset(
                    forTokenUTF16Offset: tokenOffset, in: text, collapses: collapses),
                editorOffset, "editor offset \(editorOffset)")
        }
    }

    func testUnknownTokenStaysLiteralLength() {
        // 未知心情 key 渲染留原文，占格数与记号原文相同，换算不压缩。
        let text = "a[mood:unknownkey]b"
        let length = (text as NSString).length
        XCTAssertEqual(
            BearyInlineToken.editorUTF16Offset(
                forTokenUTF16Offset: length, in: text, collapses: collapses),
            length)
        XCTAssertEqual(
            BearyInlineToken.tokenUTF16Offset(
                forEditorUTF16Offset: length, in: text, collapses: collapses),
            length)
        XCTAssertEqual(
            BearyInlineToken.editorUTF16Offset(
                forTokenUTF16Offset: 5, in: text, collapses: collapses),
            5)
    }

    func testOffsetsClampAndHandleEmojiUTF16() {
        // 表情占 2 个 UTF-16 格，记号在其后仍按 1 格附件换算。
        let text = "\u{1F642}[mood:happy]x"
        XCTAssertEqual(
            BearyInlineToken.editorUTF16Offset(
                forTokenUTF16Offset: (text as NSString).length, in: text, collapses: collapses),
            4)
        XCTAssertEqual(
            BearyInlineToken.tokenUTF16Offset(
                forEditorUTF16Offset: 3, in: text, collapses: collapses),
            14)
        XCTAssertEqual(
            BearyInlineToken.editorUTF16Offset(
                forTokenUTF16Offset: 999, in: text, collapses: collapses),
            4)
        XCTAssertEqual(
            BearyInlineToken.editorUTF16Offset(
                forTokenUTF16Offset: -1, in: text, collapses: collapses),
            0)
        XCTAssertEqual(
            BearyInlineToken.tokenUTF16Offset(
                forEditorUTF16Offset: 999, in: text, collapses: collapses),
            (text as NSString).length)
    }

    func testPlainTextOffsetsUnchanged() {
        let text = "plain text only"
        for offset in [0, 5, 15] {
            XCTAssertEqual(
                BearyInlineToken.editorUTF16Offset(
                    forTokenUTF16Offset: offset, in: text, collapses: collapses),
                offset)
            XCTAssertEqual(
                BearyInlineToken.tokenUTF16Offset(
                    forEditorUTF16Offset: offset, in: text, collapses: collapses),
                offset)
        }
    }
}

final class BearyTagPathTests: XCTestCase {
    func testExplicitCreationQueryLeavesTheBodyAlone() {
        func query(_ text: String, marked: Bool = false, complete: Bool = true,
                   known: [String] = [], selected: [String] = [], offset: Int = 0) -> String? {
            BearyTagPath.creationQuery(body: text, selection: NSRange(location: text.utf16.count - offset, length: 0),
                                       marked: marked, authoritative: complete, known: known, selected: selected)
        }
        let body = "☀️ 昨天\n#生活/旅行"
        XCTAssertEqual(query(body, known: ["生活", "生活/美食"]), "生活/旅行")
        XCTAssertEqual(query("#Books"), "Books")
        XCTAssertNil(query(body, marked: true))
        XCTAssertNil(query(body, complete: false))
        XCTAssertNil(query(body, offset: 1))
        XCTAssertNil(query(body, offset: 3))
        XCTAssertNil(query("#Books/New", known: ["BOOKS/new"]))
        XCTAssertNil(query("#Books/New", selected: ["books/new"]))
        for text in ["#", "#/", "#A/", "#A/B/C", "#A／B", "a#B", "#" + String(repeating: "a", count: 21)] {
            XCTAssertNil(query(text), text)
        }
        XCTAssertTrue(BearyTagPath.tokenRanges(body: body, candidates: ["生活", "生活/美食"]).isEmpty)
        XCTAssertEqual(BearyTagPath.tokenRanges(body: body, candidates: ["生活/旅行"]).map { $0.name }, ["生活/旅行"])
        XCTAssertEqual(body, "☀️ 昨天\n#生活/旅行")
    }

    func testChildFieldAndQuotaAtConfirmation() {
        XCTAssertEqual(BearyTagPath.childPath(parent: "A", input: " B "), "A/B")
        for child in ["", " ", "B/C", "B／C", "#B", String(repeating: "a", count: 19)] {
            XCTAssertNil(BearyTagPath.childPath(parent: "A", input: child))
        }
        let root = String(repeating: "书", count: 18)
        XCTAssertTrue(BearyTagPath.acceptsParent(root))
        XCTAssertFalse(BearyTagPath.acceptsParent(root + "书"))
        XCTAssertNotNil(BearyTagPath.childPath(parent: root, input: "B"))
        let nine = Set((1...9).map { String($0) })
        XCTAssertTrue(BearyTagPath.permitsCreation(existing: nine, pending: ["a/b"], limit: 10))
        XCTAssertFalse(BearyTagPath.permitsCreation(existing: nine.union(["a"]), pending: ["a/b"], limit: 10))
        XCTAssertTrue(BearyTagPath.permitsCreation(existing: nine.union(["a", "a/b"]), pending: ["a/b"], limit: 10))
    }

    func testFirstTagAfterClearRequiresProvenEmptyPrimary() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let primary = root.appendingPathComponent("primary")
        let backup = root.appendingPathComponent("backup")
        let staging = root.appendingPathComponent("staging")
        func firstTag() -> Bool {
            guard BearyEntrySyncStore.strictlyEmptyTagBucket(primary: primary, backup: backup, staging: staging)
            else { return false }
            return BearyTagPath.CreationQuota(initialKeys: [], requiresLocalScope: true)
                .permits(["first"], limit: 10)
        }
        try fm.createDirectory(at: primary, withIntermediateDirectories: false)
        try Data("broken".utf8).write(to: primary.appendingPathComponent("marker"))
        XCTAssertFalse(firstTag())
        try fm.removeItem(at: primary)
        XCTAssertTrue(firstTag())
        try fm.createDirectory(at: primary, withIntermediateDirectories: false)
        XCTAssertTrue(firstTag())
        for dir in [backup, staging] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            XCTAssertFalse(firstTag())
            try fm.removeItem(at: dir)
        }
        try Data("[]".utf8).write(to: primary.appendingPathComponent("2026-01-01.json"))
        XCTAssertFalse(firstTag())
    }

    func testPickerQuotaCountsPrivateKeysWithoutPublishingNames() {
        var quota = BearyTagPath.CreationQuota(initialKeys: Set((1...7).map { String($0) }))
        quota.include([" Locked ", "LOCKED", "archive", "  "], trim: true)
        quota.include(["1", "Archive"], trim: false)
        for _ in 0..<100 {
            XCTAssertTrue(quota.permits(["extra"], limit: 10))
            XCTAssertFalse(quota.permits(["extra", "other"], limit: 10))
        }
        quota.include(["parent/child"], trim: true)
        XCTAssertTrue(quota.permits(["locked", "archive"], limit: 10))
        XCTAssertFalse(quota.permits(["parent"], limit: 10))
    }

    func testDerivedHierarchyKeepsLegacyAndCountsUniqueEntries() {
        let groups = BearyTagPath.groups([
            (id: "a", tags: ["Books", "Books/Prince", "Books/Notes", "BOOKS/PRINCE"]),
            (id: "b", tags: ["books/Prince"]),
            (id: "c", tags: ["Books//Else", "Books/ Two", "Books/More/Deep"]),
            (id: "d", tags: ["Travel"])
        ])
        let root = groups.first { BearyTagPath.key($0.name) == "books" }
        XCTAssertEqual(root?.directCount, 1)
        XCTAssertEqual(root?.aggregateCount, 2)
        XCTAssertEqual(root?.children.map { $0.count }.sorted(), [1, 2])
        for invalid in ["Books//Else", "Books/ Two", "Books/More/Deep"] {
            XCTAssertTrue(groups.contains { $0.name == invalid })
            XCTAssertFalse(BearyTagPath.matchesBranch(invalid, query: "Books"))
        }
        XCTAssertTrue(BearyTagPath.matchesBranch("BOOKS/Prince", query: "Books"))
        XCTAssertFalse(BearyTagPath.matchesBranch("Bookstore/Prince", query: "Books"))
        XCTAssertFalse(BearyTagPath.matches("Books/Prince", query: "Books", includeDescendants: false))
    }

    func testCompletePathAndPartialHierarchyDoNotBindParent() {
        let known = ["\u{4E66}\u{7C4D}", "\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}", "\u{4E66}\u{7C4D}/\u{968F}\u{7B14}"]
        func tags(_ body: String) -> [String] { BearyTagPath.tokenRanges(body: body, candidates: known).map { $0.name } }
        XCTAssertEqual(tags("#\u{4E66}\u{7C4D}/"), [])
        XCTAssertEqual(tags("#\u{4E66}\u{7C4D}/\u{5C0F}"), [])
        XCTAssertEqual(tags("#\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}"), ["\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}"])
        XCTAssertEqual(tags("#\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}/\u{5176}\u{4ED6}"), [])
        XCTAssertEqual(tags("#\u{4E66}\u{7C4D}  #\u{4E66}\u{7C4D}/\u{968F}\u{7B14}"), ["\u{4E66}\u{7C4D}", "\u{4E66}\u{7C4D}/\u{968F}\u{7B14}"])
        XCTAssertEqual(tags("@\u{4E66}\u{7C4D} #\u{4E66}\u{7C4D}/\u{968F}\u{7B14}"), ["\u{4E66}\u{7C4D}/\u{968F}\u{7B14}"])
        XCTAssertEqual(BearyTagPath.tokenRanges(body: "#\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}/\u{5176}\u{4ED6}", candidates: ["\u{4E66}\u{7C4D}", "\u{4E66}\u{7C4D}/\u{5C0F}"]).map { $0.name }, [])
        XCTAssertEqual(BearyTagPath.tokenRanges(body: "#\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}", candidates: ["\u{4E66}\u{7C4D}/\u{5C0F}"]).map { $0.name }, [])
        XCTAssertEqual(BearyTagPath.tokenRanges(body: "#\u{4E66}\u{7C4D}//\u{65E7}", candidates: ["\u{4E66}\u{7C4D}//\u{65E7}"]).map { $0.name }, ["\u{4E66}\u{7C4D}//\u{65E7}"])
    }

    func testUnicodeEditingQueryAndValidation() {
        let body = "🙂 #\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}"
        let query = BearyTagPath.editingQuery(body: body, selection: NSRange(location: (body as NSString).length, length: 0))
        XCTAssertEqual(query?.text, "\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}")
        XCTAssertEqual(query.map { (body as NSString).substring(with: $0.range) }, "#\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}")
        XCTAssertTrue(BearyTagPath.acceptsNew("\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}"))
        for invalid in ["\u{4E66}\u{7C4D}/", "\u{4E66}\u{7C4D}//\u{5C0F}\u{738B}\u{5B50}", "\u{4E66}\u{7C4D}/\u{5C0F} \u{738B}\u{5B50}", "\u{4E66}\u{7C4D}／\u{5C0F}\u{738B}\u{5B50}"] {
            XCTAssertFalse(BearyTagPath.acceptsNew(invalid))
        }
        XCTAssertNil(BearyTagPath.editingQuery(body: "@\u{4E66}\u{7C4D}", selection: NSRange(location: 3, length: 0)))
        XCTAssertNil(BearyTagPath.editingQuery(body: "#\u{4E66}\u{7C4D}\u{FFFC}", selection: NSRange(location: 4, length: 0)))
        XCTAssertEqual(BearyTagPath.searchQuery("#\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}"), "\u{4E66}\u{7C4D}/\u{5C0F}\u{738B}\u{5B50}")
        XCTAssertNil(BearyTagPath.searchQuery("#"))
    }
}
