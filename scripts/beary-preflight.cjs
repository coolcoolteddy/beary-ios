'use strict'
// Beary project guard only. No network, subprocess, prompt/transcript or diary reads.
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const {createHash} = require('node:crypto')
const root = path.resolve(__dirname, '..')
const dir = path.join(root, '.beary-preflight')
const hash = s => createHash('sha256').update(s).digest('hex')
const brief = id => [
  'Beary: before design, mockups, code or delegation, apply ui-walkthrough then ponytail.',
  'First check the latest accepted reference and the real entry point, not a retired screen.',
  'Read both skills with: node scripts/beary-preflight.cjs read ' + id,
  'Then run from repo root: node scripts/beary-preflight.cjs confirm ' + id + ' CODE "entry and goal" "counter-scenario" "minimal solution"',
  'Replace CODE with the receipt printed after both skills. Use 3 distinct task-specific short statements, not placeholders. No private data.',
  'No extra user confirmation or testing is implied. A correction starts a new check. Pure read-only status replies need no receipt.'
].join('\n')

const fallback = {
  'ui-walkthrough': 'Trace the actual entry and approved final design. Identify the normal goal, an opposite valid use, empty/error states, interruption, undo and a visible result. Do not invent consent. Static review is not device verification.',
  ponytail: 'Read the active caller and its constraints. Reuse a native component or existing path. Solve the cause with the smallest complete change. Do not introduce modes, extra prompts or services for hypothetical cases. Preserve data, privacy and accessibility.'
}
function material() {
  const bases = [
    ['.config', 'magpie', 'library', 'skills'],
    ['.codex', 'skills', 'magpie-skills', '.skills'],
    ['.config', 'opencode', 'skills', 'magpie-skills', '.skills']
  ]
  const parts = Object.keys(fallback).map(name => {
    for (const base of bases) {
      try {
        const f = path.join(os.homedir(), ...base, name, 'SKILL.md')
        const stat = fs.statSync(f)
        if (!stat.isFile() || stat.size > 128 * 1024) continue
        const text = fs.readFileSync(f, 'utf8').trim()
        if (text && !text.includes('\0')) return '## ' + name + ' (installed)\n' + text
      } catch { /* Try the next known location, never scan home. */ }
    }
    return '## ' + name + ' (Beary checklist only; original unavailable)\n' + fallback[name]
  })
  const text = parts.join('\n\n')
  return {text, code: hash(text).slice(0,16)}
}

const review = /^node (?:\.\/)?scripts\/beary-preflight\.cjs confirm ([a-f0-9]{32}) ([a-f0-9]{16}) "([^"$&|<>^%!\\\x60\r\n]{4,160})" "([^"$&|<>^%!\\\x60\r\n]{4,160})" "([^"$&|<>^%!\\\x60\r\n]{4,160})"$/
function valid(command, id) {
  const m = command.trim().match(review)
  if (!m || m[1] !== id || m[2] !== material().code) return false
  const answers = m.slice(3).map(s => s.trim().toLowerCase())
  return new Set(answers).size === 3 && answers.every(s =>
    (s.match(/[\p{L}\p{N}]/gu) || []).length >= 4 &&
    !/^(entry and goal|counter-scenario|minimal solution|入口与用户目标|另一种用法或中断|最小改法和保留项|todo|none|null|pass|test|placeholder|待补充|不适用)$/.test(s))
}
function classify(name, input, id) {
  const tool = String(name).toLowerCase()
  if (tool === 'write_stdin') return input?.chars ? 'guard' : 'inspect'
  if (['bash','shell','exec_command','powershell','shell_command'].includes(tool)) {
    const cmd = String(input?.command ?? input?.cmd ?? '').trim()
    if (cmd === 'node scripts/beary-preflight.cjs read ' + id) return 'read'
    if (valid(cmd, id)) return 'review'
    // Only simple inspection commands; no command chains or output redirection.
    if (!/[;&|<>$%\x60\r\n()]/.test(cmd) && !/--(pre|exec|open-files-in-pager|output|ext-diff|textconv)\b/.test(cmd) &&
        /^(?:pwd|ls|dir|cat|head|tail|rg|grep|wc|type|Get-Content|Get-ChildItem|Select-String|git (?:status|diff|log|show|grep|ls-files|rev-parse))(\s|$)/i.test(cmd)) return 'inspect'
    return 'guard'
  }
  if (/^(?:read|glob|list|grep|view_image|webfetch|websearch|skill|update_plan|todowrite|request_user_input|question)$/.test(tool)) return 'inspect'
  if (/^mcp__.+__(?:read|fetch|get|search|list|find|view)(?:_|$)/.test(tool)) return 'inspect'
  return 'guard'
}

// Hooks only inspect receipts. A denied/cancelled shell invocation cannot issue one.
function location(id, create = false) {
  if (!/^[0-9a-f]{32}$/.test(id)) throw Error('Missing Beary work key')
  if (create) fs.mkdirSync(dir,{recursive:true,mode:0o700})
  if (!fs.existsSync(dir)) return null
  if (fs.lstatSync(dir).isSymbolicLink() || fs.realpathSync(dir)!==path.join(fs.realpathSync(root),'.beary-preflight')) throw Error('Invalid state folder')
  return path.join(dir,id)
}
function clear(id) {
  const file = location(id)
  if (file && fs.existsSync(file) && fs.lstatSync(file).isFile()) fs.unlinkSync(file)
}
function setStage(id,value) {
  const file = location(id,true)
  clear(id)
  fs.writeFileSync(file,value,{flag:'wx',mode:0o600})
}
function stage(id) {
  const file = location(id)
  if (!file || !fs.existsSync(file)) return ''
  const st = fs.lstatSync(file)
  if (!st.isFile() || st.size > 64 || Date.now()-st.mtimeMs>86400000) return ''
  return fs.readFileSync(file,'utf8')
}
function permit(id, name, input) {
  const action = classify(name,input,id)
  if (action === 'inspect' || action === 'read') return true
  const value = stage(id)
  if (action === 'review') return value === 'read:'+material().code
  return value === 'ready'
}
function packet(e) {
  const event = e.hook_event_name
  const id = e.session_id && e.turn_id && hash(JSON.stringify([root,e.session_id,e.turn_id,e.agent_id || ''])).slice(0,32)
  if (event === 'UserPromptSubmit' || event === 'SubagentStart') {
    if (id) clear(id)
    return {hookSpecificOutput:{hookEventName:event,additionalContext:brief(id || 'SEE_TOOL_FEEDBACK')}}
  }
  if (event === 'Stop' || event === 'SubagentStop') {
    if (id) clear(id)
    return {}
  }
  if (event !== 'PreToolUse') return {}
  if (id && permit(id,e.tool_name,e.tool_input)) return {}
  if (!id && classify(e.tool_name,e.tool_input,'')==='inspect') return {}
  return {hookSpecificOutput:{hookEventName:event,permissionDecision:'deny',
    permissionDecisionReason:id ? brief(id) : 'Beary: missing session/turn identity. Check Codex hook support.'}}
}
module.exports = {brief, permit, clear, packet, main}
if (require.main === module) main()
function main(argv = process.argv.slice(2)) {
  const [action,id,code,...answers] = argv
  if (action === 'hook') {
    try { console.log(JSON.stringify(packet(JSON.parse(fs.readFileSync(0,'utf8'))))) }
    catch { console.log(JSON.stringify({hookSpecificOutput:{hookEventName:'PreToolUse',permissionDecision:'deny',permissionDecisionReason:'Beary: check project hook setup.'}})) }
    return
  }
  if (action === 'read' && !code) {
    const info = material()
    process.stdout.write(info.text+'\n\n'+brief(id)+'\nCODE: '+info.code+'\n', error => {
      if (error) process.exitCode = 1
      else setStage(id,'read:'+info.code)
    })
    return
  }
  if (action === 'confirm' && stage(id)==='read:'+code && valid(
        'node scripts/beary-preflight.cjs confirm '+id+' '+code+' '+answers.map(s=>JSON.stringify(s)).join(' '),id)) {
    setStage(id,'ready')
    console.log('Beary: review recorded. No test, release or extra permission granted.')
    return
  }
  console.error(brief(id || 'TURN'))
  process.exitCode=1
}
