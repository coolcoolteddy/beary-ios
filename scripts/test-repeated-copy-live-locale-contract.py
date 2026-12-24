#!/usr/bin/env python3
"""The shared text table resolves localized strings on every access."""
from pathlib import Path
import re
s=(Path(__file__).resolve().parents[1]/"ios/App/App/BearyRepeatedCopy.swift").read_text()
properties=re.findall(r'^    static var (\w+): String \{ NSLocalizedString\("([^"]+)", comment: ""\) \}$',s,re.M)
assert len(properties)==10
assert len(set(keys for _,keys in properties))==10
assert not re.search(r'^    static let .*NSLocalizedString',s,re.M)
print("shared localized copy source contract passed")
