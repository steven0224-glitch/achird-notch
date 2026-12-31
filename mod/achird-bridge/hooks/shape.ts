// Pure builders for the wire bodies. Only the fields the app reads leave this file:
// no prompt text, answers, commands, or tool arguments other than the plan tool's input.
// The only path sent is the session `cwd` in `session.start`.

export const PLAN_TOOL = 'mcp__ccd_turn__update_plan'

type Context = { tokens?: number; window: number; percent?: number }
type Limit = { kind: string; percentUsed: number; resetsAt?: string }
type Usage = { context: Context; rateLimits: Limit[] }

export function startBody(sessionId: string, hostSessionId: string | undefined, cwd: string, model: string | undefined) {
  return { sessionId, ...(hostSessionId ? { hostSessionId } : {}), cwd, ...(model ? { model } : {}) }
}

// Engine units arrive with absent fields left out; keep them out of the body too
export function measureBody(sessionId: string, usage: Usage) {
  const { tokens, window, percent } = usage.context
  return {
    sessionId,
    context: { ...(tokens === undefined ? {} : { tokens }), window, ...(percent === undefined ? {} : { percent }) },
    rateLimits: usage.rateLimits.map(l => ({ kind: l.kind, percentUsed: l.percentUsed, ...(l.resetsAt === undefined ? {} : { resetsAt: l.resetsAt }) })),
  }
}

// Only the plan tool's input goes along (the app rebuilds the step list from it); other arguments stay home
export function toolBody(sessionId: string, e: Record<string, unknown>) {
  const { tool, tool_use_id: _id, agentId, ...input } = e
  return {
    sessionId,
    tool,
    ...(typeof agentId === 'string' ? { agentId } : {}),
    ...(tool === PLAN_TOOL ? { plan: input } : {}),
  }
}

export function turnStartBody(sessionId: string) {
  return { sessionId }
}

export function turnCompleteBody(sessionId: string, e: { reason: string; durationMs: number }) {
  return { sessionId, reason: e.reason, durationMs: e.durationMs }
}
