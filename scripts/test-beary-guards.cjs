'use strict'
// Fixtures are inert input to the pure classifier. No shell or hook invocation.
const assert = require('node:assert/strict')
const guard = require('./beary-guards.cjs')
const deny = [
  'HUSKY=0 git commit -m msg', 'kill -9 -1', 'git push --force-with-lease',
  'git push --force origin main', 'git -C ios push -uf origin main',
  'git push origin +HEAD:main', 'git push --force-with-lease=main:abc',
  'git push --mirror', 'git commit -n', 'git commit -anm msg',
  'git push --no-verify', 'git -c core.hooksPath=/dev/null commit -m msg',
  'echo ok && git merge --no-verify branch', "bash -lc 'git push -f'",
  'kill -9 0', 'kill -- -1', 'kill $pid', 'kill 42 43', 'kill $(pgrep node)',
  'pkill -f node', 'killall Xcode', 'ps | xargs kill', 'taskkill /IM node.exe /F',
  'Stop-Process -Name node', 'echo text > package-lock.json', 'tee ./package-lock.json',
  'sed -i s/a/b/ ios/App/CapApp-SPM/Package.swift', 'cd ios/App && rm App/config.xml',
  "apply_patch <<'PATCH'\n*** Update File: package-lock.json\nPATCH"
]
const allow = [
  'git -C ios status', 'git -c color.ui=false diff', 'git commit -m "kill -9 0"',
  'git status', 'git diff -- package-lock.json', 'git log --grep="git push -f"',
  'git push origin main', 'git commit -m "git push -f; killall examples"',
  'git commit -m "--no-verify"', 'git commit -am "normal work"', 'git push -n',
  'git add package-lock.json', 'git grep -- --no-verify', 'git branch -f example',
  'cat package-lock.json', 'cp package-lock.json copy.txt', 'npm ci', 'npm install',
  'npx cap sync ios', 'kill -0 42', 'kill -l', 'kill -TERM 4321', 'ps aux',
  'echo "pkill -f x"', 'echo hi # git push -f', 'rg "killall" scripts',
  "cat <<'EOF'\ngit push --force\nEOF", 'node scripts/beary-preflight.cjs read abc'
]
for (const cmd of deny) assert.ok(guard('exec_command',{cmd}),cmd)
for (const command of allow) assert.equal(guard('bash',{command}),undefined,command)
const cases = [
  ['shell',{command:['git','push','-f']},true],
  ['edit',{filePath:'ios/App/App/public/index.html'},true],
  ['write',{filePath:'ios/App/App/capacitor.config.json'},true],
  ['apply_patch',{patchText:'*** Update File: a\n*** Move to: package-lock.json'},true],
  ['apply_patch','*** Delete File: ios/App/CapApp-SPM/Package.swift',true],
  ['read',{filePath:'package-lock.json'},false],
  ['write',{filePath:'docs/package-lock.json'},false],
  ['edit',{filePath:'ios/App/App.xcodeproj/project.pbxproj'},false],
  ['apply_patch',{input:'*** Update File: package.json\n+package-lock.json'},false],
  ['exec_command',{cmd:'echo text > ../package-lock.json',workdir:'scripts'},true]
]
for (const [name,input,blocked] of cases) assert.equal(Boolean(guard(name,input)),blocked,name)
console.log('Beary guard samples:',deny.length+allow.length+cases.length)

const paths = require('node:path')
const win = guard.createGuard(paths.win32, 'C:\\Work\\Beary')
const cwd = 'c:\\WORK\\beary'
const blockedWindows = [
  'Copy-Item a .\\PACKAGE-LOCK.JSON -Force',
  'Copy-Item -Destination "C:\\WORK\\BEARY\\package-lock.json" -LiteralPath a',
  'copy-item -Path input IOS\\APP\\CAPAPP-SPM\\PACKAGE.SWIFT -Force',
  'New-Item -ItemType File -Force -Path PACKAGE-LOCK.JSON',
  'New-Item .\\ios\\App\\App -Name Config.xml -ItemType File -Force',
  'Clear-Content .\\IOS\\APP\\APP\\PUBLIC\\a.js',
  'Set-Content -Path C:\\Work\\Beary\\PACKAGE-LOCK.JSON -Value text',
  'powershell.exe -NoProfile -NonInteractive -Command "git push -f"',
  "pwsh -NoLogo -NoProfile -Command 'kill $pid'",
  'pwsh -NonInteractive -NoProfile -c git push -f',
  'C:\\Tools\\pwsh.exe -NoProfile -Command "Stop-Process -Name node"',
  'git config core.hooksPath /dev/null',
  'git config --local --replace-all core.hooksPath NUL',
  'git config --global core.hookspath nul',
  'git config set --local core.hooksPath NUL',
  'git -C ios config --system --add core.hooksPath /dev/null'
]
const allowedWindows = [
  'Copy-Item PACKAGE-LOCK.JSON copy.json -Force',
  'Copy-Item -LiteralPath package-lock.json -Destination D:\\Work\\Beary\\package-lock.json',
  'Copy-Item -Destination tmp.json -Path package-lock.json',
  'Copy-Item -Path package-lock.json tmp.json -Force',
  'New-Item -ItemType File -Force -Path scratch.txt',
  'New-Item -Path docs -Name package-lock.json -Force',
  'Get-Content .\\PACKAGE-LOCK.JSON',
  'pwsh -NoLogo -NoProfile -NonInteractive -Command "git status"',
  'powershell -NoProfile -Command "git commit -m normal"',
  'pwsh -NonInteractive -Command npm ci',
  'pwsh -NoProfile -Command "npx cap sync ios"',
  'git config --local core.hooksPath', 'git config --list',
  'git config --get core.hooksPath NUL', 'git config get core.hooksPath /dev/null',
  'git config --global core.hooksPath .githooks',
  'git config --replace-all core.hooksPath .hooks /dev/null',
  'git config user.name NUL'
]
for (const command of blockedWindows) assert.ok(win('powershell',{command},cwd),command)
for (const command of allowedWindows) assert.equal(win('powershell',{command},cwd),undefined,command)
assert.ok(win('edit',{filePath:'..\\PACKAGE-LOCK.JSON'},cwd+'\\scripts'))
assert.ok(win('shell',{command:['pwsh','-NoProfile','-Command','git push -f']},cwd))
assert.equal(win('write',{filePath:'D:\\Work\\Beary\\package-lock.json'},cwd),undefined)
assert.equal(guard.createGuard(paths.posix,'/repo')('edit',{filePath:'PACKAGE-LOCK.JSON'}),undefined)
console.log('Additional samples:',blockedWindows.length+2,'blocked,',allowedWindows.length+2,'allowed')
