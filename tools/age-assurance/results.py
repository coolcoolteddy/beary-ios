import json
import re
import sys
from pathlib import Path


def expected():
    source = Path(__file__).resolve().parents[2] / "ios/App/BearyCoreTests/BearyAgeAssuranceTests.swift"
    return re.findall(r"\bfunc (test\w+)\(", source.read_text("utf8")) + [
        "testAgePresentationRequiresCurrentUncoveredUnlockedWindow", "testAppFactoryDisabled"]


def validate(doc):
    pending = [doc]
    seen = []
    while pending:
        node = pending.pop()
        if isinstance(node, list):
            pending.extend(node)
        elif isinstance(node, dict):
            pending.extend(node.values())
            if node.get("nodeType") == "Test Case":
                names = re.findall(r"\btest\w+", node.get("name", ""))
                if len(names) != 1 or node.get("result") != "Passed":
                    return False
                seen.extend(names)
    return len(set(seen)) == 20 and sorted(seen) == sorted(expected())


if __name__ == "__main__":
    if not validate(json.loads(Path(sys.argv[1]).read_text("utf8"))):
        sys.exit("HOLD missing, repeated or unsuccessful test")
    print("20 isolated tests passed")
