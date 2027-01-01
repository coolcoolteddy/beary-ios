'use strict'
// Project-local accident guard, not a shell interpreter or an authorization grant.
// No execution, process inspection, environment access, logging or saved input.
const native = require('node:path')
module.exports = createGuard(native, native.resolve(__dirname, '..'))
module.exports.createGuard = createGuard

function createGuard(path, root) {
  const fold = s => path === native.win32 ? s.toLowerCase() : s
  const managed = new Set([
    'package-lock.json',
    'ios/App/CapApp-SPM/Package.swift', // Capacitor CLI ownership header
    'ios/App/App/capacitor.config.json', 'ios/App/App/config.xml' // ios/.gitignore
  ].map(fold))
  const fileReason = 'Beary: 请用包管理器或 Capacitor 生成受管文件。'
  const gitReason = 'Beary: 不允许强推或跳过 Git 校验。'
  const pidReason = 'Beary: 请先核实目标，只对单个明确的正整数 PID 操作。'

  function protectedPath(file, cwd) {
    if (typeof file !== 'string' || !file) return false
    const rel = fold(path.relative(root, path.resolve(cwd, file.replace(/\\/g, '/'))).split(path.sep).join('/'))
    const dir = fold('ios/App/App/public')
    return managed.has(rel) || rel === dir || rel.startsWith(dir + '/')
  }

  function patch(text, cwd) {
    for (const m of String(text || '').matchAll(/^\*\*\* (?:Add File|Update File|Delete File|Move to): (.+)$/gm)) {
      if (protectedPath(m[1].trim(), cwd)) return fileReason
    }
  }

  function git(args, bypass) {
    while (args[0]?.startsWith('-')) {
      const flag = args.shift()
      if (flag.startsWith('-c')) {
        const config = flag.slice(2) || args.shift() || ''
        if (/^core\.hooksPath=/i.test(config)) bypass = true
      } else if (/^(?:-C|--git-dir|--work-tree|--namespace)$/.test(flag)) args.shift()
      else if (/^--config-env=core\.hooksPath=/i.test(flag)) bypass = true
    }
    const op = args.shift()
    if (op === 'config') {
      // Only the setting operand counts, never a read's value pattern.
      while (args[0]?.startsWith('-')) {
        const option = args.shift()
        if (/^(?:--get(?:-all|-regexp|-urlmatch)?|--list|-l|--unset(?:-all)?|--show-origin|--show-scope)$/.test(option)) return
        if (['-f','--file','--type','--blob'].includes(option)) args.shift()
        if (option === '--') break
      }
      if (args[0] === 'set') {
        args.shift()
        while (args[0]?.startsWith('-')) args.shift()
      }
      if (/^core\.hooksPath$/i.test(args[0]) && /^(?:\/dev\/null|nul:?)$/i.test(args[1])) return gitReason
      return
    }
    if (!['push','commit','merge','am','rebase','cherry-pick','pull'].includes(op)) return
    if (bypass) return gitReason
    while (args.length) {
      const a = args.shift()
      if (a === '--') return op === 'push' && args.some(x => x.startsWith('+')) ? gitReason : undefined
      if (/^(?:-m|-F|-C|-c|--message|--file|--author|--date|--push-option|-o|--receive-pack|--repo)$/.test(a)) {
        args.shift()
        continue
      }
      if (a === '--no-verify' || op === 'commit' && /^-[aqvs]*n/.test(a)) return gitReason
      if (op === 'push' && (/^--(?:force(?:-with-lease)?|mirror)(?:=|$)/.test(a) ||
          /^-[quvnd46]*f/.test(a) || a.startsWith('+'))) return gitReason
    }
  }

  function segment(words, cwd) {
    const args = words.slice()
    let bypass = false
    while (args.length && (/^\w+=/.test(args[0]) || /^(?:sudo|command|env|exec|builtin)$/.test(args[0]))) {
      if (/^(?:HUSKY=0|HUSKY_SKIP_HOOKS=1)$/.test(args.shift())) bypass = true
    }
    const op = path.basename(args.shift() || '').toLowerCase().replace(/\.exe$/, '')
    if (op === 'git') return git(args,bypass)
    if (op === 'apply_patch') return patch(args[0],cwd)
    if (/^(?:pkill|killall|killall5|tskill)$/.test(op) && !['--help','--version'].includes(args[0])) return pidReason
    if (op === 'kill' || op === 'stop-process' || op === 'taskkill') {
      if (op === 'kill') {
        if (/^(?:-0|-l|-L|--list|--help|--version)$/.test(args[0])) return
        if (/^(?:-s|--signal)$/.test(args[0])) {
          args.shift()
          if (args.shift() === '0') return
        } else if (/^-(?:[A-Za-z]+|\d+)$/.test(args[0]) && args.length > 1) args.shift()
        if (args[0] === '--') args.shift()
      } else {
        if (args.some(a => /^(-WhatIf|\/\?)$/i.test(a))) return
        for (let i = args.length-1; i >= 0; i--) if (/^(?:-Id|-Force|\/PID|\/F)$/i.test(args[i])) args.splice(i,1)
      }
      if (args.length !== 1 || !/^[1-9]\d*$/.test(args[0])) return pidReason
    }
    if (op === 'powershell' || op === 'pwsh') {
      while (/^-(?:NoProfile|NoLogo|NonInteractive|NoP|NonI)$/i.test(args[0])) args.shift()
      if (/^-(?:c|command)$/i.test(args[0]) && args.length > 1) {
        return args.length === 2 ? shell(args[1],cwd) : segment(args.slice(1),cwd)
      }
    }
    if (/^(?:sh|bash|zsh|pwsh|powershell)$/.test(op) && /^-(?:[el]*c|command)$/i.test(args[0]) && args[1])
      return shell(args[1], cwd)
    if (op === 'xargs' && args.some(x => /^(kill|pkill|killall)$/.test(x))) return pidReason
    if (op === 'copy-item' || op === 'new-item') {
      const positional = []
      let source, dest, name
      for (let i = 0; i < args.length; i++) {
        const flag = args[i].toLowerCase()
        if (flag === '-whatif') return
        if (flag === '-destination') dest = args[++i]
        else if (flag === '-path' || flag === '-literalpath') source = args[++i]
        else if (flag === '-name') name = args[++i]
        else if (/^-(?:itemtype|type|value|erroraction|filter|include|exclude|attributes)$/.test(flag)) i++
        else if (!flag.startsWith('-')) positional.push(args[i])
      }
      const target = op === 'copy-item' ? dest ?? positional[source ? 0 : 1]
        : path.join(source ?? positional[0] ?? '.', name ?? '')
      if (protectedPath(target,cwd)) return fileReason
      return
    }
    if (op === 'cp' || op === 'install') return protectedPath(args.at(-1), cwd) ? fileReason : undefined
    if (/^(?:rm|mv|tee|touch|truncate|unlink|set-content|add-content|clear-content|out-file|remove-item|move-item)$/.test(op) ||
        /^(?:sed|perl)$/.test(op) && args.some(x => /^-i|^--in-place/.test(x))) {
      if (args.some(x => protectedPath(x,cwd))) return fileReason
    }
  }

  function shell(command, cwd) {
    // Keep quoted strings as data. Skip literal here-doc bodies (including examples).
    const text = command.replace(/<<-?\s*'(\w+)'[^\n]*\n([\s\S]*?)^\1[ \t]*$/gm,
      (_, end) => '<<' + end + '\n')
    let words = [], comment = false, redirect = false
    for (const m of text.matchAll(/(?:[^\s;&|><'"]+|'[^']*'|"(?:\\.|[^"\\])*")+|>>?|\n|[;&|<]/g)) {
      const raw = m[0]
      if (raw.startsWith('#')) comment = true
      if (comment && raw !== '\n') continue
      comment = false
      if (/^[;&|\n]$/.test(raw)) {
        redirect = false
        const reason = segment(words,cwd)
        if (reason) return reason
        if (words[0] === 'cd' && words[1]) cwd = path.resolve(cwd,words[1])
        words = []
      } else {
        const value = raw.replace(/'([^']*)'|"((?:\\.|[^"\\])*)"/g, (_,a,b) => a ?? b)
        if (redirect && protectedPath(value,cwd)) return fileReason
        redirect = /^>>?$/.test(raw)
        words.push(value)
      }
    }
    return segment(words,cwd)
  }

  return function guard(name, input, directory = root) {
    const tool = String(name).toLowerCase()
    const cwd = path.resolve(root, directory || '.', input?.workdir || input?.cwd || '.')
    if (tool === 'apply_patch' || tool === 'patch')
      return patch(typeof input === 'string' ? input : input?.patchText ?? input?.patch ?? input?.input ?? input?.diff, cwd)
    if (/^(?:write|edit|multiedit|write_file|edit_file|create_file|delete_file|move_file)$/.test(tool)) {
      for (const key of ['filePath','file_path','path','destination','newPath'])
        if (protectedPath(input?.[key],cwd)) return fileReason
    }
    if (!/^(?:bash|shell|exec_command|powershell|shell_command|write_stdin)$/.test(tool)) return
    const command = input?.command ?? input?.cmd ?? input?.chars ?? input
    if (Array.isArray(command)) return segment(command,cwd)
    if (typeof command !== 'string') return
    if (/(?:^|[\n;&|])\s*apply_patch\b/.test(command) && patch(command,cwd)) return fileReason
    return shell(command,cwd)
  }
}
