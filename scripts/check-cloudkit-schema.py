#!/usr/bin/env python3
"""CloudKit 写字段与 schema.ckdb 机器对账：代码写了 ckdb 没有的字段即红。

背景：同族事故已两次——代码先写新字段、生产 schema 缺字段，保存被
生产环境拒、同步腿失败重试（docs/cloudkit/SCHEMA.md 部署记录）。
此前收尾全靠人工规矩（先入文件→导入→部署→回读），本脚本把
「写面字段 ⊆ ckdb 字段集」左移成硬闸门，经 tools/beary-lint.sh
链式调用进 CI（增量/diff-file 模式拦，--full 只盘点恒 exit 0，
与 check-local-first 同口径）。

对账范围：
  - docs/cloudkit/schema.ckdb 全部 RECORD TYPE 的字段集；
  - BearyCloudKitMapping.swift 写面，按函数所属 RecordType 逐类型
    对账：record["x"] = / fields["x"] = / var fields 字典字面量 /
    writeFields([...]) 字典字面量 / 清理清单 for key in [...]；
  - BearyCloudKitSync.swift 写面：record/ckRecord/copy["x"] = /
    attach(field: "x") / hashesField:/assetsField: 调用点字面量，
    每个字面量须先在 SYNC_FIELD_TYPES 登记所属类型再对账，
    未登记的新字面量直接红（逼登记时确认 ckdb 已有该字段）；
  - RecordType 常量须都在 ckdb 里；ckdb 里没有 RecordType 对应
    的类型须在 RETIRED_TYPES 登记理由；每类型须含 encPayload
    （writeFields 对所有类型清它，旧密文双读迁移靠它在位）。

动态字段 allowlist（每条写清理由，新增动态写面须同步补登记）：
  - image<index>/live<index>：索引展开上限 12（Mapping 清理
    0..<12、Sync attachAssets 清理 0..<12 且挂接 prefix(12)，
    第 13 张起走 EntryAttachment 独立记录），展开 image0…11 /
    live0…11 逐个对账；源码里出现大于 12 的 0..<N / prefix(N)
    绑定在含 image/live 字面量的文件里即红。
  - Mapping record[key]：writeFields 的 key 来自各调用点 fields
    字典（已逐字面量对账）；update(entry) 清理清单的 key 来自
    for key in [...] 字面量数组（已对账）。不产生新字段名。
  - Mapping record[encryptedPayloadField]：常量值 encPayload，
    单独断言每类型都有。
  - Sync record[key]：decryptRecordAssetsInPlace 里 key 来自
    record.allKeys()，只就地替换已有 asset 字段的值，不引入
    新字段名。
  - Sync record[hashesField]/record[assetsField]：值来自
    attachProfileAssetList 调用点的 hashesField:/assetsField:
    字面量（已对账）。
  - Sync record[field]：attachAssets 内 attach(field:) 的
    field 来自 attach(field: "…") 调用点字面量（已对账）。
  - payload/content 等 STRING 字段内部的 JSON 键（dict["x"]）
    不是 CKRecord 字段，不对账；探针测试的 imageAsset 不在
    生产写面内，不对账。

用法：
  python3 scripts/check-cloudkit-schema.py [repo-root]
  python3 scripts/check-cloudkit-schema.py --full [repo-root]
  python3 scripts/check-cloudkit-schema.py --diff-file <f> [repo-root]
  python3 scripts/check-cloudkit-schema.py --base <ref> [repo-root]
    （--diff-file/--base 只为对齐 beary-lint 调用链签名；对账是
    全量静态检查，不看 diff，任一模式都查全写面。）
退出码：0 通过；1 对账失败；2 读文件/解析失败。
"""
import pathlib
import re
import sys

CKDB = "docs/cloudkit/schema.ckdb"
MAPPING = "ios/App/App/BearyCloudKitMapping.swift"
SYNC = "ios/App/App/BearyCloudKitSync.swift"

# Sync 写面字面量 -> 所属 RECORD TYPE。Sync 里记录类型由调用上下文
# 决定、字面量本身不带类型，故登记表是唯一归属依据；新字面量未
# 登记即红，登记时须确认 ckdb 对应类型已有该字段并已部署生产。
SYNC_FIELD_TYPES = {
    # DiaryEntry asset 槽位（attachAssets 挂接/清理）
    "video0": "DiaryEntry",
    "poster0": "DiaryEntry",
    "voice0": "DiaryEntry",
    "songMetadata": "DiaryEntry",
    # Draft 媒体平行列表（attachDraftAssets 等）
    "mediaHashes": "Draft",
    "mediaAssets": "Draft",
    # DiaryBook 封面 asset（attachCoverAsset）
    "coverAsset": "DiaryBook",
    # EntryAttachment 字节 asset
    "asset": "EntryAttachment",
    # ProfileAssets 头像/表情/评论图（attachProfileAssets 等；
    # emojiHashes/emojiAssets 为已删表情的清理写，字段保留）
    "avatarAsset": "ProfileAssets",
    "emojiHashes": "ProfileAssets",
    "emojiAssets": "ProfileAssets",
    "commentHashes": "ProfileAssets",
    "commentAssets": "ProfileAssets",
}

# ckdb 里保留定义、代码已无 RecordType 对应的退役类型。
RETIRED_TYPES = {
    # 2026-12-22 功能删除后退役：Production 类型删不掉，保留
    # 定义；客户端停写停读、拉到存量记录即删（SCHEMA.md 部署记录）。
    "PastSelfMessage",
}

# Mapping 里不带 RecordType 标记的写字段函数 -> 所属类型。
# writeEntryFields 只被 entry 的 record(for:)/update(_:with:) 调用。
MAPPING_FUNCTION_TYPES = {
    "writeEntryFields": "DiaryEntry",
}

INDEXED_PREFIXES = ("image", "live")
INDEX_LIMIT = 12

# 动态下标写面登记：变量名 -> 理由（见文件头 allowlist）。
DYNAMIC_WRITES = {
    MAPPING: {"key", "encryptedPayloadField"},
    SYNC: {"key", "hashesField", "assetsField", "field"},
}


def strip_line_comments(text):
    """剥 // 行注释，保留字符串字面量（含 \\(index) 插值）原样。"""
    out = []
    for line in text.splitlines():
        buf = []
        in_str = False
        i = 0
        while i < len(line):
            ch = line[i]
            if in_str:
                buf.append(ch)
                if ch == "\\" and i + 1 < len(line):
                    buf.append(line[i + 1])
                    i += 2
                    continue
                if ch == '"':
                    in_str = False
                i += 1
                continue
            if ch == '"':
                in_str = True
                buf.append(ch)
                i += 1
                continue
            if ch == "/" and i + 1 < len(line) and line[i + 1] == "/":
                break
            buf.append(ch)
            i += 1
        out.append("".join(buf))
    return "\n".join(out)


def parse_ckdb(text):
    """RECORD TYPE 名 -> 字段名集合。"""
    body = re.sub(r"//[^\n]*", "", text)
    schema = {}
    for m in re.finditer(r"RECORD\s+TYPE\s+(\w+)\s*\((.*?)\)\s*;", body, re.S):
        fields = []
        for part in m.group(2).split(","):
            part = part.strip()
            if part:
                fields.append(part.split()[0])
        if len(fields) != len(set(fields)):
            raise ValueError(f"ckdb {m.group(1)} 有重复字段")
        schema[m.group(1)] = set(fields)
    if not schema:
        raise ValueError("ckdb 解析出 0 个 RECORD TYPE")
    return schema


def bracket_span(text, start):
    """text[start] 为 '['，返回配平的 ']' 下标（跳过字符串内括号）。"""
    depth = 0
    in_str = False
    i = start
    while i < len(text):
        ch = text[i]
        if in_str:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_str = False
        elif ch == '"':
            in_str = True
        elif ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError("字典/数组字面量括号不配平")


def dict_literal_keys(text, start):
    """从 '[' 起的字典字面量里取 "key": 形式的键。"""
    end = bracket_span(text, start)
    return re.findall(r'"(\w+)"\s*:', text[start:end + 1])


def expand_indexed(field):
    """image\\(index) -> image0…image11；普通字段原样返回单元素。"""
    m = re.fullmatch(r"(image|live)\\\(index\)", field)
    if m:
        return [f"{m.group(1)}{i}" for i in range(INDEX_LIMIT)]
    return [field]


def check_index_bounds(path, text, errors):
    """含 image/live 插值的文件里，索引绑定不得超过上限 12。"""
    if not re.search(r'"(?:image|live)\\\(index\)"', text):
        return
    for pat in (r"0\.\.<(\d+)", r"\.prefix\((\d+)\)"):
        for m in re.finditer(pat, text):
            # prefix(50) 等与图片无关的截断不在 attach 上下文；
            # 只认 0..<N 全量绑定与 prefix(12) 同族的小上限绑定：
            # N>12 且出现在 image/live 字面量 2000 字符内才算。
            n = int(m.group(1))
            if n <= INDEX_LIMIT:
                continue
            window = text[max(0, m.start() - 2000):m.start() + 2000]
            if re.search(r'"(?:image|live)\\\(index\)"', window):
                line = text[:m.start()].count("\n") + 1
                errors.append(
                    f"{path}:{line} 索引绑定 {m.group(0)} 超过上限 "
                    f"{INDEX_LIMIT}，会写出 ckdb 没有的 "
                    f"image{INDEX_LIMIT}+/live{INDEX_LIMIT}+ 字段")


def mapping_write_fields(text, record_types, errors):
    """Mapping 写面：RECORD TYPE -> {字段: 首现行号}。"""
    starts = [(m.start(), m.group(1)) for m in re.finditer(
        r"^\s*(?:private\s+)?static\s+func\s+(\w+)", text, re.M)]
    starts.append((len(text), ""))
    writes = {}
    for (pos, name), (end, _) in zip(starts, starts[1:]):
        chunk = text[pos:end]
        base_line = text[:pos].count("\n") + 1
        fields = {}  # 字段 -> 行号

        def add(field, offset):
            for expanded in expand_indexed(field):
                fields.setdefault(
                    expanded, base_line + chunk[:offset].count("\n"))

        for m in re.finditer(r'\b(?:record|fields)\["([^"]+)"\]\s*=(?!=)',
                             chunk):
            add(m.group(1), m.start())
        for m in re.finditer(
                r"var\s+fields\s*:\s*\[String:\s*Any\]\s*=\s*\[", chunk):
            for key in dict_literal_keys(chunk, m.end() - 1):
                add(key, m.start())
        for m in re.finditer(r"writeFields\(\s*\[", chunk):
            for key in dict_literal_keys(chunk, m.end() - 1):
                add(key, m.start())
        for m in re.finditer(r"for\s+key\s+in\s*\[", chunk):
            span_end = bracket_span(chunk, m.end() - 1)
            for key in re.findall(r'"(\w+)"', chunk[m.end():span_end]):
                add(key, m.start())
            if "encryptedPayloadField" in chunk[m.end():span_end]:
                add("encPayload", m.start())
        if not fields:
            continue
        type_match = re.search(r"RecordType\.(\w+)", chunk)
        if type_match:
            type_name = record_types.get(type_match.group(1))
            if type_name is None:
                errors.append(
                    f"{MAPPING} 函数 {name} 引用未知 "
                    f"RecordType.{type_match.group(1)}")
                continue
        elif name in MAPPING_FUNCTION_TYPES:
            type_name = MAPPING_FUNCTION_TYPES[name]
        else:
            errors.append(
                f"{MAPPING} 函数 {name} 写了字段 {sorted(fields)} "
                f"但无法判定所属 RECORD TYPE（无 RecordType 标记、"
                f"未在 MAPPING_FUNCTION_TYPES 登记）")
            continue
        for field, line in fields.items():
            writes.setdefault(type_name, {}).setdefault(field, line)
    return writes


def sync_write_fields(text, errors):
    """Sync 写面：RECORD TYPE -> {字段: 首现行号}，经登记表归属。"""
    writes = {}

    def add(field, offset):
        line = text[:offset].count("\n") + 1
        for expanded in expand_indexed(field):
            if expanded != field:
                type_name = "DiaryEntry"  # image/live 槽位恒属日记
            else:
                type_name = SYNC_FIELD_TYPES.get(expanded)
            if type_name is None:
                errors.append(
                    f"{SYNC}:{line} 写字段 {expanded!r} 未在 "
                    f"SYNC_FIELD_TYPES 登记所属类型；先确认 ckdb "
                    f"对应类型已有该字段并已部署生产，再登记")
                continue
            writes.setdefault(type_name, {}).setdefault(expanded, line)

    for m in re.finditer(
            r'\b(?:record|ckRecord|copy)\["([^"]+)"\]\s*=(?!=)', text):
        add(m.group(1), m.start())
    for m in re.finditer(r'attach\(field:\s*"([^"]+)"', text):
        add(m.group(1), m.start())
    for m in re.finditer(r'(?:hashesField|assetsField):\s*"([^"]+)"', text):
        add(m.group(1), m.start())
    return writes


def check_dynamic_writes(path, text, errors):
    allowed = DYNAMIC_WRITES[path]
    for m in re.finditer(
            r"\b(?:record|ckRecord|copy)\[([A-Za-z_]\w*)\]\s*=(?!=)", text):
        if m.group(1) not in allowed:
            line = text[:m.start()].count("\n") + 1
            errors.append(
                f"{path}:{line} 动态字段写 [{m.group(1)}] 未登记；"
                f"字段名来源须可枚举对账后补进 DYNAMIC_WRITES "
                f"并写清理由")


def main(argv):
    full = False
    root = pathlib.Path(".")
    i = 1
    while i < len(argv):
        arg = argv[i]
        if arg == "--full":
            full = True
        elif arg == "--diff-file":
            i += 1  # 参数只为对齐调用链签名，对账不看 diff
            if i >= len(argv):
                print("--diff-file 缺参数", file=sys.stderr)
                return 2
        elif arg == "--base":
            i += 1
            if i >= len(argv):
                print("--base 缺参数", file=sys.stderr)
                return 2
        elif arg.startswith("--"):
            print(f"未知参数：{arg}", file=sys.stderr)
            return 2
        else:
            root = pathlib.Path(arg)
        i += 1

    try:
        ckdb_text = (root / CKDB).read_text(encoding="utf-8")
        mapping_text = strip_line_comments(
            (root / MAPPING).read_text(encoding="utf-8"))
        sync_text = strip_line_comments(
            (root / SYNC).read_text(encoding="utf-8"))
        schema = parse_ckdb(ckdb_text)
    except (OSError, ValueError) as exc:
        print(f"check-cloudkit-schema 读取/解析失败：{exc}",
              file=sys.stderr)
        return 2

    errors = []

    record_types = dict(re.findall(
        r'static\s+let\s+(\w+)\s*=\s*"(\w+)"',
        mapping_text[mapping_text.find("enum RecordType"):]))
    if not record_types:
        print("check-cloudkit-schema 解析失败：Mapping 里找不到 "
              "RecordType 常量", file=sys.stderr)
        return 2
    for const, type_name in sorted(record_types.items()):
        if type_name not in schema:
            errors.append(
                f"{MAPPING} RecordType.{const} = {type_name!r} "
                f"不在 {CKDB} 里")
    for type_name in sorted(schema):
        if type_name not in record_types.values() \
                and type_name not in RETIRED_TYPES:
            errors.append(
                f"{CKDB} 类型 {type_name} 无 RecordType 对应、"
                f"也未在 RETIRED_TYPES 登记退役理由")
        if "encPayload" not in schema[type_name]:
            errors.append(
                f"{CKDB} 类型 {type_name} 缺 encPayload"
                f"（writeFields 对所有类型清它、旧密文双读靠它）")

    check_index_bounds(MAPPING, mapping_text, errors)
    check_index_bounds(SYNC, sync_text, errors)
    check_dynamic_writes(MAPPING, mapping_text, errors)
    check_dynamic_writes(SYNC, sync_text, errors)

    writes = mapping_write_fields(mapping_text, record_types, errors)
    for type_name, fields in sync_write_fields(sync_text, errors).items():
        for field, line in fields.items():
            writes.setdefault(type_name, {}).setdefault(field, line)

    checked = 0
    for type_name in sorted(writes):
        for field, line in sorted(writes[type_name].items()):
            checked += 1
            if field not in schema.get(type_name, set()):
                errors.append(
                    f"{type_name}.{field}（写面首现约第 {line} 行）"
                    f"不在 {CKDB} 的 {type_name} 字段集里；"
                    f"先把字段入 ckdb 并部署生产，再写代码")

    total_fields = sum(len(f) for f in schema.values())
    if errors:
        print(f"check-cloudkit-schema 失败：{len(errors)} 处对账不齐"
              f"（ckdb {len(schema)} 类型/{total_fields} 字段，"
              f"写面对账 {checked} 个字段）：")
        for err in errors:
            print(f"  {err}")
        print("说明：生产 schema 缺字段时保存会被拒、同步腿失败重试；"
              "新字段顺序是先入 docs/cloudkit/schema.ckdb 与 "
              "SCHEMA.md、导入 Development 验证、部署 Production "
              "并回读，再发写新字段的包。")
        return 0 if full else 1
    print(f"check-cloudkit-schema 通过：ckdb {len(schema)} 类型/"
          f"{total_fields} 字段，Mapping/Sync 写面 {checked} 个字段"
          f"全部在对应类型字段集内。")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
