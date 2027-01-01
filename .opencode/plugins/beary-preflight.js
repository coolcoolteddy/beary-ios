// OpenCode 2.x project hook: no global changes or edits to user prompts.
import {randomBytes} from 'node:crypto'
import gate from '../../scripts/beary-preflight.cjs'
import guard from '../../scripts/beary-guards.cjs'

export default {
  id: 'beary-preflight',
  async setup(ctx) {
    const keys = new Map()
    function ticket(sessionID) {
      if (!sessionID) throw new Error('Beary preflight needs OpenCode sessionID')
      if (!keys.has(sessionID)) keys.set(sessionID,randomBytes(16).toString('hex'))
      return keys.get(sessionID)
    }
    await ctx.session.hook('prompt', event => {
      const previous = keys.get(event.sessionID)
      if (previous) gate.clear(previous)
      keys.delete(event.sessionID)
    })
    await ctx.session.hook('context', event => {
      event.system.push({type:'text', text:gate.brief(ticket(event.sessionID))})
    })
    await ctx.tool.hook('execute.before', event => {
      const id = ticket(event.sessionID)
      const reason = guard(event.tool,event.input,ctx.directory)
      if (reason) throw new Error(reason)
      if (!gate.permit(id,event.tool,event.input)) throw new Error(gate.brief(id))
    })
  }
}
