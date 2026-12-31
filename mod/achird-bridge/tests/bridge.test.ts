import { expect, mock, test } from 'claude-code/testing'

import { measureBody, startBody, toolBody, turnCompleteBody, turnStartBody } from '../hooks/shape.ts'

type Post = { url: string; headers: Record<string, string>; body: any }

const USAGE = {
  startedAt: 0,
  context: { tokens: 5000, window: 1000000, percent: 1 },
  rateLimits: [{ kind: 'five_hour', percentUsed: 12.5, resetsAt: '2026-11-07T10:00:00.000Z' }],
}

// Fake HOME, token file, session ids and network; every fetch lands in `posts`
function stub(on: any, posts: Post[], opts: { token?: string | null; fetch?: (clock: any) => Promise<any> } = {}) {
  const clock = mock.clock(on)
  mock.env(on, { HOME: '/home/me', CLAUDE_CODE_HOST_SESSION_ID: 'local_abc' })
  on('session.start', () => ({ cwd: '/work' }))
  on('session.id', () => ({ value: 'sess-1234' }))
  on('session.model', () => ({ value: 'claude-fable-5-1' }))
  on('session.usage', () => ({ value: USAGE }))
  on('fs.read', (_: any, e: any) => {
    if (opts.token === null) return { deny: 'no such file' }
    return { value: String(e.path) === '/home/me/Library/Application Support/achird notch/hook-token' ? (opts.token ?? 'tok\n') : '' }
  })
  on('http.fetch', async (_: any, e: any) => {
    posts.push({ url: e.url, headers: e.init?.headers, body: JSON.parse(e.init?.body ?? 'null') })
    if (opts.fetch) return opts.fetch(clock)
    return { value: { status: 204, ok: true, headers: {}, text: '' } }
  })
  on('tool.call', () => ({ result: 'ok' }))
  on('turn.start', ($: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  on('session.measure', ($: any, e: any) => ({ changed: e.changed }))
  return clock
}

async function boot($: any, clock: any, posts: Post[]) {
  await $.session.start({ cwd: '/work' })
  await clock.settle()
  posts.length = 0
}

test('session.start posts ids to the loopback server with the token, then one measure', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts)
  await $.session.start({ cwd: '/work' })
  await clock.settle()
  expect(posts.map(p => p.url)).toEqual([
    'http://127.0.0.1:52733/achird/mod/session.start',
    'http://127.0.0.1:52733/achird/mod/session.measure',
  ])
  expect(posts[0].headers['x-achird-token']).toBe('tok')
  expect(posts[0].headers['content-type']).toBe('application/json')
  expect(posts[0].body).toEqual({ sessionId: 'sess-1234', hostSessionId: 'local_abc', cwd: '/work', model: 'claude-fable-5-1' })
  expect(posts[1].body).toEqual({
    sessionId: 'sess-1234',
    context: { tokens: 5000, window: 1000000, percent: 1 },
    rateLimits: [{ kind: 'five_hour', percentUsed: 12.5, resetsAt: '2026-11-07T10:00:00.000Z' }],
  })
})

test('a Bash tool call carries no command', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts)
  await boot($, clock, posts)
  await $.tool.call({ tool: 'Bash', command: 'rm -rf secret', description: 'x' })
  await clock.settle()
  expect(posts.length).toBe(1)
  expect(posts[0].body).toEqual({ sessionId: 'sess-1234', tool: 'Bash' })
  expect(JSON.stringify(posts[0].body)).not.toContain('rm -rf')
})

test('update_plan carries its raw input as plan, a subagent call carries agentId', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts)
  await boot($, clock, posts)
  const items = [{ content: 'a', status: 'in_progress' }, { content: 'b', status: 'pending' }]
  await $.tool.call({ tool: 'mcp__ccd_turn__update_plan', items, scope: 'first_task' })
  await $.tool.call({ tool: 'mcp__ccd_turn__update_plan', advance: true, agentId: 'a1' })
  await clock.settle()
  expect(posts[0].body.plan.items).toEqual(items)
  expect(posts[0].body.agentId).toBeUndefined()
  expect(posts[1].body).toEqual({ sessionId: 'sess-1234', tool: 'mcp__ccd_turn__update_plan', agentId: 'a1', plan: { advance: true } })
})

test('turn events post for the main loop only', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts)
  await boot($, clock, posts)
  await $.turn.start({ text: 'secret prompt', turnId: 't1' })
  await $.turn.start({ text: 'sub', turnId: 't2', agentId: 'a1' })
  await $.turn.complete({ answer: 'secret answer', durationMs: 1200, isAborted: false, turnId: 't1', reason: 'answer' })
  await $.turn.complete({ answer: 'sub', durationMs: 5, isAborted: false, turnId: 't2', reason: 'answer', agentId: 'a1' })
  await clock.settle()
  expect(posts.map(p => p.url.split('/').pop())).toEqual(['turn.start', 'turn.complete'])
  expect(posts[0].body).toEqual({ sessionId: 'sess-1234' })
  expect(posts[1].body).toEqual({ sessionId: 'sess-1234', reason: 'answer', durationMs: 1200 })
})

test('session.measure posts context and limits, leaving out what the engine lacks', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts)
  await boot($, clock, posts)
  await $.session.measure({ context: { window: 200000 }, rateLimits: [{ kind: 'seven_day', percentUsed: 3 }], changed: ['context', 'rateLimits'] })
  await clock.settle()
  expect(posts[0].url).toBe('http://127.0.0.1:52733/achird/mod/session.measure')
  expect(posts[0].body).toEqual({ sessionId: 'sess-1234', context: { window: 200000 }, rateLimits: [{ kind: 'seven_day', percentUsed: 3 }] })
})

test('an unreadable token file means no fetch at all', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts, { token: null })
  await $.session.start({ cwd: '/work' })
  await $.tool.call({ tool: 'Read' })
  await $.turn.start({ text: 'x', turnId: 't1' })
  await clock.settle()
  expect(posts.length).toBe(0)
})

test('an empty token file means no fetch at all', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts, { token: '' })
  await $.session.start({ cwd: '/work' })
  await $.tool.call({ tool: 'Read' })
  await $.turn.start({ text: 'x', turnId: 't1' })
  await clock.settle()
  expect(posts.length).toBe(0)
})

test('a 401 drops the cached token, so the next send reads the file again', async ($, on) => {
  const posts: Post[] = []
  let status = 204
  const opts: { token: string; fetch: () => Promise<any> } = {
    token: 'old\n',
    fetch: async () => ({ value: { status, ok: status < 300, headers: {}, text: '' } }),
  }
  const clock = stub(on, posts, opts)
  await boot($, clock, posts)
  status = 401
  await $.tool.call({ tool: 'Read' })
  await clock.settle()
  opts.token = 'new\n'
  status = 204
  await $.tool.call({ tool: 'Read' })
  await clock.settle()
  // Without a 401 the cached token stays in use
  opts.token = 'newer\n'
  await $.tool.call({ tool: 'Read' })
  await clock.settle()
  expect(posts.map(p => p.headers['x-achird-token'])).toEqual(['old', 'new', 'new'])
})

test('tool.call reaches next while the fetch never finishes, and the in-flight count is capped at 8', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts, { fetch: c => c.sleep(10 * 60 * 1000).then(() => ({ value: { status: 204, ok: true, headers: {}, text: '' } })) })
  await $.session.start({ cwd: '/work' })
  for (let i = 0; i < 12; i++) await $.tool.call({ tool: 'Read' })
  await clock.advance(1)
  expect(posts.length).toBe(8)
})

test('the in-flight cap releases once the capped fetches finish', async ($, on) => {
  const posts: Post[] = []
  let slow = false
  const ok = { value: { status: 204, ok: true, headers: {}, text: '' } }
  const clock = stub(on, posts, { fetch: c => (slow ? c.sleep(10 * 60 * 1000).then(() => ok) : Promise.resolve(ok)) })
  await boot($, clock, posts)
  slow = true
  for (let i = 0; i < 12; i++) await $.tool.call({ tool: 'Read' })
  await clock.advance(1)
  expect(posts.length).toBe(8)
  slow = false
  await clock.advance(10 * 60 * 1000)
  await clock.settle()
  await $.tool.call({ tool: 'Edit' })
  await clock.settle()
  expect(posts.length).toBe(9)
  expect(posts[8].body).toEqual({ sessionId: 'sess-1234', tool: 'Edit' })
})

test('the engine-bound result of a hook is unchanged', async ($, on) => {
  const posts: Post[] = []
  const clock = stub(on, posts)
  await boot($, clock, posts)
  const r = await $.tool.call({ tool: 'Read', file_path: '/etc/hosts' })
  expect(r).toEqual({ result: 'ok' })
})

test('shape functions build the wire bodies without prompt text, answers, commands or paths', () => {
  expect(startBody('s', undefined, '/w', 'm')).toEqual({ sessionId: 's', cwd: '/w', model: 'm' })
  expect(measureBody('s', { context: { window: 10, tokens: undefined }, rateLimits: [] })).toEqual({ sessionId: 's', context: { window: 10 }, rateLimits: [] })
  expect(toolBody('s', { tool: 'Edit', tool_use_id: 'u', file_path: '/x', old_string: 'a' })).toEqual({ sessionId: 's', tool: 'Edit' })
  expect(toolBody('s', { tool: 'mcp__ccd_turn__update_plan', tool_use_id: 'u', done: [1] }).plan).toEqual({ done: [1] })
  expect(turnStartBody('s')).toEqual({ sessionId: 's' })
  expect(turnCompleteBody('s', { reason: 'error', durationMs: 7, answer: 'zzz' })).toEqual({ sessionId: 's', reason: 'error', durationMs: 7 })
})
