#!/usr/bin/env python3
"""One reviewed integration per disposable macOS workspace. No GitHub writes.
Run with a trusted expected base, commit and tree. Never run on a personal Mac.
A local receipt is not a GitHub check or a release approval.
"""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess as sp
import sys
import tempfile
import uuid

def output(*cmd):
    return sp.check_output(cmd, text=True, timeout=45).strip()

def require(condition, message):
    if not condition:
        raise RuntimeError(message)

def pin(args):
    for sha in [args.base, args.head, args.tree]:
        require(re.fullmatch('[0-9a-f]{40}', sha), 'Use full object IDs')
    require(output('git','rev-parse','HEAD') == args.head, 'Wrong commit')
    require(output('git','rev-parse','HEAD^{tree}') == args.tree, 'Wrong tree')
    require(output('git','rev-parse','HEAD^1') == args.base, 'Expected a direct integration over the reviewed base')
    require(not output('git','status','--porcelain','--untracked-files=normal'), 'Unreviewed working copy')

def counts(data, one=False):
    totals = [data.get(k) for k in ('passedTests','failedTests','skippedTests')]
    require(all(type(v) is int and v >= 0 for v in totals), 'Missing native test counts')
    passed, failed, skipped = totals
    require(passed > 0 and failed == 0 and data.get('result') == 'Passed', 'No successful test run')
    if one:
        require((passed, skipped) == (1,0), 'Dedicated native method must pass exactly once')
    return dict(passed=passed, failed=failed, skipped=skipped)

def inventory(log, totals):
    expected = {}
    for line in Path(__file__).with_name('beary-core-expected.txt').read_text().splitlines():
        outcome, name = line.split()
        require(outcome in ('passed','skipped') and name not in expected, 'Bad test manifest')
        expected[name] = outcome
    require(len(expected) >= 1760, 'Incomplete test manifest')
    actual = {}
    for cls, method, result in re.findall(
            r"Test Case '-\[BearyCoreTests\.([^ ]+) ([^\]]+)\]' (passed|skipped|failed) ", log):
        case = cls+'.'+method
        require(case not in actual, 'Repeated or retried test: '+case)
        require(result == 'passed' or (result == 'skipped' and expected.get(case) == 'skipped'),
                'Failed or unexpected skip: '+case)
        actual[case] = result
    require(expected.keys() <= actual.keys(), 'Baseline test missing')
    for result in ('passed','skipped','failed'):
        require(list(actual.values()).count(result) == totals[result], 'Inconsistent native totals')
    return sorted(name for name, status in actual.items() if status == 'skipped')

# DAV physical tests exercise the same shared local row, attachment, restore
# and deletion machinery. Do not reserve the approval gate for DAV filenames.
DAV_SHARED_PATH = re.compile(
    r'ios/App/App/(?:BearyEntrySyncStore|BearyDiaryAttachments|BearyBackup|BearyBackupPackage|'
    r'BearyDraftSync|BearyDraftStore[^/]*|BearyLocalClearDurableState|BearyPaths|'
    r'BearyEditorPreparedFile|BearyTrashSyncStore|BearyTombstoneStore)\.swift'
    r'|ios/App/App\.xcodeproj/project\.pbxproj'
)
def needs_dav_review(paths):
    return any('webdav' in p.lower() or re.search(r'(?:^|/)(?:Beary)?DAV|run-dav-',p)
               or DAV_SHARED_PATH.fullmatch(p) for p in paths)

# Only the independently reviewed native runner is accepted. Updating that
# runner requires a new review, not an unchecked replacement on the worker.
DAV_RUNNER_BLOB = "8ab448415ed4e3433324ae10034bbca6880e8997"
DAV_TESTS = (
    "DAVTerminalReceiptTests/testSharedWriterRejectsStaleRowAndTrash",
    "DAVRestoreAuthorityTests/testSharedQueueRestoreInterruptionAndPermanentDelete",
    "DAVRestoreAuthorityTests/testR18EveryPhysicalCutOnSharedWriter",
    "DAVDayPublicationTests/testR24SharedDayPurgeAfterInterruptedEdit",
)

def dav_authorized(args, changed):
    approval = getattr(args, 'dav_head', None)
    if approval is not None:
        require(approval == args.head, 'DAV approval must equal this exact reviewed head')
        return True
    require(not needs_dav_review(changed),
            'DAV affected: stop before native work; explicitly approve --dav-head for this head')
    return False

def dav_receipts(log, results, run_id, read_summary):
    markers = re.findall(r"^DAV isolated acceptance ([1-4]): ([^ ]+) on ([A-F0-9-]{36})$", log, re.MULTILINE)
    require(len(markers) == len(DAV_TESTS), 'Missing or duplicate DAV execution markers')
    devices = set()
    for (ordinal, name, device), expected in zip(markers, DAV_TESTS):
        require(int(ordinal) == len(devices) + 1 and name == expected, 'Wrong DAV method/order')
        require(str(uuid.UUID(device)).upper() == device and device not in devices,
                'Invalid or repeated DAV device')
        devices.add(device)
    cases = re.findall(r"^Test Case '-\[BearyCoreTests\.([^ ]+) ([^\]]+)\]' (passed|failed|skipped) ", log, re.MULTILINE)
    require([(c+'/'+m, r) for c,m,r in cases] == [(t,'passed') for t in DAV_TESTS],
            'Missing, repeated or wrong DAV result in raw test log')
    require(log.splitlines().count("DAV isolated acceptance: 4 passed, 0 failed, 0 skipped") == 1,
            'DAV runner did not finish all four methods')
    require(len(results) == len(DAV_TESTS), 'Expected exactly four new DAV result bundles')
    by_ordinal = {}
    tags = set()
    for path in results:
        match = re.fullmatch(r'DAVNative-' + re.escape(run_id) +
                             r'-1-([a-f0-9]{8})-([1-4])\.xcresult', path.name)
        require(match is not None and path.is_dir() and not path.is_symlink(), 'Invalid DAV result path')
        tag, ordinal = match[1], int(match[2])
        require(ordinal not in by_ordinal, 'Repeated DAV result ordinal')
        tags.add(tag)
        by_ordinal[ordinal] = path
    require(len(tags) == 1 and set(by_ordinal) == set(range(1, 5)), 'DAV result bundles are not one run')
    reports = []
    for ordinal, test in enumerate(DAV_TESTS, 1):
        path = by_ordinal[ordinal]
        reports.append(dict(test=test, device=markers[ordinal - 1][2],
                            result=path.name, **counts(read_summary(path), one=True)))
    return reports

def runtime_device(devices):
    choices = [(key, d['deviceTypeIdentifier']) for key, values in devices.items()
               if '.iOS-' in key for d in values if d.get('isAvailable')
               and d.get('name','').startswith('iPhone') and d.get('deviceTypeIdentifier')]
    require(choices, 'No iPhone simulator runtime')
    return next((c for c in choices if c[1].endswith(('.iPhone-15-Pro','.iPhone-16'))), choices[0])

def run(args):
    require(platform.system() == 'Darwin', 'A macOS runner is required')
    require(os.environ.get('BEARY_DISPOSABLE_MAC') == '1', 'Use only a verified isolated worker')
    pin(args)
    require(not output('git','ls-files','--others','--ignored','--exclude-standard','--directory'),
            'Use a fresh checkout without ignored files')
    require(Path('ios/App/App.xcodeproj/project.pbxproj').is_file(), 'Start in the repository root')
    changed = output('git','diff','--name-only','--no-renames',args.base,args.head).splitlines()
    run_dav = dav_authorized(args, changed)
    if run_dav:
        require(output('git','hash-object','scripts/run-dav-native-acceptance.py') == DAV_RUNNER_BLOB,
                'DAV runner differs from the reviewed source')
    if os.environ.get('BEARY_OUTPUT'):
        parent = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
        root = parent/'beary-acceptance'
        require(Path(os.environ['BEARY_OUTPUT']).resolve() == root, 'Unexpected output location')
        root.mkdir(mode=0o700, exist_ok=False)
    else:
        root = Path(tempfile.mkdtemp(prefix='beary-batch-')).resolve()
    print('Evidence directory:', root, flush=True)
    env = dict(os.environ, RUNNER_TEMP=str(root), BEARY_PDF_DERIVED=str(root/'build-pdf-native'), CI='true',
               GITHUB_RUN_ID=uuid.uuid4().hex, GITHUB_RUN_ATTEMPT='1')
    receipt = dict(base=args.base, head=args.head, tree=args.tree, complete=False,
                   xcode=output('xcodebuild','-version'), dav='pending: exact-head approval' if run_dav else 'not targeted; no DAV result claimed',
                   visual='not verified', biometrics='physical device required')
    def stamp():
        (root/'receipt.json').write_text(json.dumps(receipt, indent=2)+'\n')
    stamp()
    def checked(*cmd, timeout=1200):
        sp.run(cmd, check=True, env=env, timeout=timeout)
    def summary(path):
        return json.loads(output('xcrun','xcresulttool','get','test-results','summary','--path',str(path)))
    for file in ['check-beary-assets','check-usage-descriptions','check-itunes-exception-registry']:
        checked(sys.executable,'scripts/'+file+'.py')
    checked(sys.executable,'scripts/check-i18n-hardcoded.py','--base',args.base)
    checked('bash','tools/beary-lint.sh','--base',args.base)
    checked('npm','ci','--ignore-scripts')
    pin(args)
    derived = root/'derived'
    common = ['-project','ios/App/App.xcodeproj','-configuration','Debug','-derivedDataPath',
              str(derived),'CODE_SIGNING_ALLOWED=NO']
    checked('xcodebuild',*common,'-scheme','App','-destination','generic/platform=iOS Simulator','build')
    app = derived/'Build/Products/Debug-iphonesimulator/App.app'
    require(app.is_dir(), 'Simulator build missing')
    runtime, model = runtime_device(json.loads(output('xcrun','simctl','list','devices','available','--json'))['devices'])
    receipt.update(runtime=runtime, model=model)
    def fresh(label, fn):
        device = output('xcrun','simctl','create',label+env['GITHUB_RUN_ID'],model,runtime)
        require(str(uuid.UUID(device)).upper()==device.upper(),'Bad disposable device identifier')
        try:
            checked('xcrun','simctl','boot',device,timeout=90)
            checked('xcrun','simctl','bootstatus',device,'-b',timeout=150)
            fn(device)
        finally:
            sp.run(['xcrun','simctl','shutdown',device],timeout=45,check=False)
            checked('xcrun','simctl','delete',device,timeout=60)
    def core(device):
        result = root/'Core.xcresult'
        log = root/'core.log'
        with log.open('xb') as stream:
            sp.run(['xcodebuild',*common,'-scheme','BearyCoreTests','-destination','platform=iOS Simulator,id='+device,
                    '-parallel-testing-enabled','NO','-resultBundlePath',str(result),'test'],
                   check=True, stdout=stream, stderr=sp.STDOUT, timeout=1200, env=env)
        receipt['core']=counts(summary(result))
        receipt['skips']=inventory(log.read_text(errors='replace'), receipt['core'])
        stamp()
    fresh('Beary-Core-',core)
    if any(PDF_PATH.fullmatch(p) for p in changed):
        checked('bash',str(Path(__file__).resolve().with_name('beary-batch-pdf.sh')),timeout=1150)
        receipt['pdf']=counts(summary(root/'build-pdf-native/PDFNative.xcresult'),one=True)
    else:
        receipt['pdf']='not affected'
    stamp()
    if args.capture:
        def capture(device):
            checked(sys.executable,'scripts/run-bounded-ci-command.py','175',sys.executable,
                    'scripts/capture-paper-clip.py',device,str(app),str(root/'paper-clip'),timeout=210)
            clip=root/'paper-clip'
            require((clip/'commit.txt').read_text().strip()==args.head and (clip/'native.mov').stat().st_size>0,'Missing footage')
        fresh('Beary-161-Clip-',capture)
        receipt['visual']='baseline clip only; review gestures separately'
    pin(args)
    receipt['native_core_finished']=True
    if run_dav:
        receipt['dav']='incomplete: waiting for all four isolated results'
        stamp()
        result_dir = Path('build')
        require(not result_dir.is_symlink(), 'Unsafe DAV result directory')
        result_dir.mkdir(exist_ok=True)
        require(result_dir.is_dir() and not list(result_dir.glob('DAVNative-*.xcresult')),
                'Preexisting DAV result; use a fresh isolated checkout')
        require(not list(Path('.').glob('build-dav-native-*')), 'Use a fresh DAV checkout')
        dav_log = root/'dav.log'
        with dav_log.open('xb') as stream:
            # The existing runner owns each simulator lifecycle. Do not
            # duplicate or bypass its native isolation and result gates.
            command = [sys.executable,'scripts/run-dav-native-acceptance.py']
            with sp.Popen(command, stdout=stream, stderr=sp.STDOUT, env=env) as worker:
                try:
                    status = worker.wait(timeout=2700)
                except sp.TimeoutExpired:
                    # SIGTERM allows the original runner's interruption handler
                    # to unwind its one verified device before a hard deadline.
                    worker.terminate()
                    try:
                        worker.wait(timeout=90)
                    except sp.TimeoutExpired:
                        worker.kill()
                        worker.wait(timeout=5)
                    raise
                require(status == 0, 'DAV native runner failed')
        results = list(result_dir.glob('DAVNative-*.xcresult'))
        reports = dav_receipts(dav_log.read_text(errors='replace'), results,
                               env['GITHUB_RUN_ID'], summary)
        # The reviewed runner builds in a unique checkout-relative directory.
        # Keep pin() strict: move only this run's derived build out of the worktree.
        tag = results[0].name[len("DAVNative-"):].rsplit("-",1)[0]
        build = Path("build-dav-native-" + tag)
        require(build.is_dir() and not build.is_symlink() and not (root/'derived-dav').exists(),
                'Expected a fresh DAV build directory')
        shutil.move(str(build), str(root/'derived-dav'))
        target = root/'dav-native'
        target.mkdir(mode=0o700)
        for path in results:
            shutil.move(str(path), str(target/path.name))
        receipt['dav']=dict(status='passed', tests=reports)
        stamp()
    pin(args)
    receipt['complete']=True
    stamp()
    print(json.dumps(receipt))

PDF_PATH = re.compile(r'ios/App/App/BearyPDF(?:Engine|Source|Studio)\.swift|ios/App/App/BearyScreenshotSeed\.swift|ios/App/BearyScreenshotTests/BearyScreenshotTests\.swift|scripts/(?:test-pdf-private-delivery-contract|run-bounded-ci-command|run-beary-batch-mac)\.py|scripts/beary-batch-pdf\.sh|\.depot/workflows/ios\.yml')

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    for field in ('base','head','tree'):
        parser.add_argument('--'+field,required=True)
    parser.add_argument('--capture',action='store_true')
    parser.add_argument('--dav-head', help='Explicit approval for the four native DAV methods on this exact head')
    run(parser.parse_args())
