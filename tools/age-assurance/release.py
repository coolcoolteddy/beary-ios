"""Check effective App settings and real Release compiler inputs, without dumping credentials."""
import json
from pathlib import Path
import sys


def verify(rows, dd, compiled):
    matches = [row["buildSettings"] for row in rows if row.get("target") == "App"]
    if len(matches) != 1:
        raise ValueError("Expected one App target")
    settings = matches[0]
    required = dict(TARGET_NAME="App", CONFIGURATION="Release", PLATFORM_NAME="iphoneos",
                    CODE_SIGNING_ALLOWED="NO", CODE_SIGNING_REQUIRED="NO", EXECUTABLE_PATH="App.app/App")
    if any(settings.get(k) != v for k, v in required.items()):
        raise ValueError("Wrong target, platform, configuration or signing")
    if "BEARY_DAR_" in str(settings) or "DEBUG" in settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split():
        raise ValueError("Unexpected compilation conditions")
    binary = (Path(settings["TARGET_BUILD_DIR"]) / settings["EXECUTABLE_PATH"]).resolve()
    binary.relative_to(dd.resolve())
    if compiled:
        temp = Path(settings["TARGET_TEMP_DIR"]).resolve()
        temp.relative_to(dd.resolve())
        sources = {"BearyAgeAssurance.swift", "BearyDeclaredAgeAdapter.swift", "SceneDelegate.swift"}
        lists = list(temp.rglob("App.SwiftFileList"))
        if not lists or any(not sources.issubset({Path(s.strip('"')).name for s in f.read_text().splitlines()})
                            for f in lists):
            raise ValueError("Missing App Release Swift inputs")
    return binary


if __name__ == "__main__":
    print(verify(json.loads(Path(sys.argv[1]).read_text()), Path(sys.argv[2]), sys.argv[3:] == ["--compiled"]))
