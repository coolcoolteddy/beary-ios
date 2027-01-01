#!/usr/bin/env python3
"""Film the genuine first-entry return on a separate disposable CI simulator."""
import json, os, select, signal, subprocess as sp, sys, time, uuid
from pathlib import Path

SIM = ["xcrun", "simctl"]
def run(*args, timeout=30):
    return sp.check_output(args, timeout=timeout, text=True).strip()
def wait_marker(tmp, name, timeout):
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        if (tmp/"BearyParity161Clip-failed").exists():
            raise RuntimeError("First-paper admission or actual animation failed")
        if (tmp/("BearyParity161Clip-"+name)).exists(): return
        time.sleep(.08)
    raise TimeoutError(name)
def screenshot(device, target):
    run(*SIM,"io",device,"screenshot",str(target),timeout=10)
    with target.open("rb") as f: prefix=f.read(8)
    if target.stat().st_size<1024 or prefix!=b"\x89PNG\r\n\x1a\n": raise RuntimeError("Invalid PNG")
def main():
    if len(sys.argv)!=4 or os.environ.get("CI")!="true":
        raise SystemExit("CI only: UUID BUILT_APP OUTPUT_DIR")
    device=str(uuid.UUID(sys.argv[1])).upper()
    app=Path(sys.argv[2]).resolve(strict=True)
    output=Path(sys.argv[3]).resolve()
    if Path(os.environ["RUNNER_TEMP"]).resolve() not in output.parents:
        raise SystemExit("Output must be under RUNNER_TEMP")
    data=json.loads(run(*SIM,"list","devices","booted","--json"))["devices"]
    chosen=[v for rows in data.values() for v in rows if v.get("udid","").upper()==device]
    if len(chosen)!=1 or not chosen[0]["name"].startswith("Beary-161-First-") or chosen[0]["state"]!="Booted":
        raise SystemExit("Not the dedicated first-paper simulator")
    if sp.run([*SIM,"get_app_container",device,"com.teddyhn.beary","data"],capture_output=True,timeout=20).returncode==0:
        raise SystemExit("Already installed; refuse")
    output.mkdir(exist_ok=False)
    run(*SIM,"install",device,str(app),timeout=60)
    tmp=Path(run(*SIM,"get_app_container",device,"com.teddyhn.beary","data"))/"tmp"
    run(*SIM,"privacy",device,"revoke","location","com.teddyhn.beary")
    (output/"first-commit.txt").write_text(run("git","rev-parse","HEAD")+"\n")
    run(*SIM,"launch",device,"com.teddyhn.beary","-BearyScreenshotPage","timeline","-BearyScreenshotSeed",
        "-BearyParity161","-BearyParity161Clip","-BearyFirstPaperClip","-AppleLanguages","(zh-Hans)","-AppleLocale","zh-Hans")
    wait_marker(tmp,"first-ready",95)
    video=sp.Popen([*SIM,"io",device,"recordVideo","--codec=h264",str(output/"first-native.mov")],stdout=sp.PIPE,stderr=sp.STDOUT)
    complete=False
    try:
        end=time.monotonic()+10; buf=b""
        while b"Recording started" not in buf:
            if video.poll() is not None or time.monotonic()>=end: raise RuntimeError("No recording handshake")
            if select.select([video.stdout],[],[],.2)[0]: buf+=os.read(video.stdout.fileno(),4096)
        screenshot(device,output/"first-before.png")
        (tmp/"BearyParity161Clip-go-first").touch(exist_ok=False)
        wait_marker(tmp,"first-mounted",38)
        wait_marker(tmp,"first-finished",10)
        screenshot(device,output/"first-after.png")
        complete=True
    finally:
        if video.poll() is None:
            video.send_signal(signal.SIGINT)
            try: video.wait(timeout=15)
            except sp.TimeoutExpired: video.kill();video.wait();complete=False
        else: complete=False
        if not complete and (output/"first-native.mov").exists():
            (output/"first-native.mov").rename(output/"first-incomplete.mov")
    if not complete or (output/"first-native.mov").stat().st_size<10000: raise RuntimeError("Incomplete recording")
    print("Observed actual first-paper mask and committed one synthetic row; inspect footage.")
if __name__=="__main__": main()
