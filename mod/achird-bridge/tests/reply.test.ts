import { expect, mock, test } from 'claude-code/testing'

function fixture(on: any) {
  const clock = mock.clock(on)
  const target = { sessionId: 'sess-1', hostSessionId: 'local_demo', turnKey: 'turn-1' }
  const command = { turnKey: target.turnKey, requestId: 'ticket-1', text: '그림 2로 해 주세요.', question: 'A or B?' }
  const state = {
    host: target.hostSessionId,
    session: target.sessionId,
    turns: 0,
    lag: 0,
    ackStatus: 204,
    outcome: 'accepted',
    lastAnswer: '문서 확인: **A or B?**',
    entered: [] as any[],
    command,
    submissions: [] as any[],
    polls: [] as any[],
    acks: [] as any[],
  }
  mock.env(on, { HOME: '/tmp/fake', CLAUDE_CODE_HOST_SESSION_ID: state.host })
  on('session.start', () => ({ cwd: '/example' }))
  on('session.end', () => ({}))
  on('session.id', () => ({ value: state.session }))
  on('session.turns', () => ({ value: state.turns }))
  on('session.messages', () => ({ value: [{ role: 'assistant', text: state.lastAnswer, toolUses: [] }, ...state.entered] }))
  on('session.model', () => ({ value: 'example' }))
  on('session.usage', () => ({ value: { context: { window: 100 }, rateLimits: [] } }))
  on('turn.start', (_: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  on('session.measure', (_: any, e: any) => ({ changed: e.changed }))
  on('fs.read', () => ({ value: 'token' }))
  on('http.fetch', async (_: any, e: any) => {
    const body = JSON.parse(e.init.body)
    const response = { status: 204, ok: true, headers: {}, text: '' }
    if (e.url.endsWith('/reply.poll')) {
      state.polls.push(body)
      if (state.lag) await clock.sleep(state.lag)
      response.text = JSON.stringify(state.command)
      response.status = 200
    } else if (e.url.endsWith('/reply.ack')) {
      state.acks.push(body)
      response.status = state.ackStatus
      response.ok = state.ackStatus < 300
    }
    return { value: response }
  })
  on('prompt.submit', (_: any, e: any) => {
    state.submissions.push(e)
    if (state.outcome === 'refused') return { drop: 'refused' }
    if (state.outcome === 'throw') throw new Error('indeterminate')
    if (state.outcome !== 'echo') {
      state.turns++
      state.entered.push({ role: 'user', text: e.text, toolUses: [] })
    }
    return { text: e.text }
  })
  return { clock, state, target, command }
}

async function start($: any, clock: any) {
  await $.session.start({ cwd: '/example' })
  await clock.settle()
}

async function complete($: any, clock: any, turnId: string) {
  await $.turn.start({ text: 'original', turnId })
  await $.turn.complete({ answer: 'A or B?', durationMs: 1, isAborted: false, turnId, reason: 'answer' })
  await clock.settle()
}

test('clicked reply is a user submission in the addressed turn; a failed receipt never resubmits', async ($, on) => {
  const { clock, state, target, command } = fixture(on)
  state.ackStatus = 500
  await start($, clock)
  await complete($, clock, target.turnKey)
  await clock.advance(2000)
  await clock.settle()
  expect(state.polls).toEqual([target])
  expect(state.submissions.length).toBe(1)
  expect(state.submissions[0].text).toBe(command.text)
  expect(state.submissions[0].origin.asUser).toBe(true)
  const receipt = { ...target, requestId: command.requestId, result: 'accepted' }
  expect(state.acks).toEqual([receipt])
  state.ackStatus = 204
  await clock.advance(2000)
  await clock.settle()
  expect(state.acks).toEqual([receipt, receipt])
  await clock.advance(2000)
  await clock.settle()
  expect(state.submissions.length).toBe(1)
})

test('a stale turn key or a turn started independently during polling cannot receive the reply', async ($, on) => {
  const { clock, state, target } = fixture(on)
  await start($, clock)
  await complete($, clock, target.turnKey)
  state.command.turnKey = 'unrelated'
  await clock.advance(2000)
  await clock.settle()
  expect(state.submissions.length).toBe(0)
  state.command.turnKey = target.turnKey
  state.lag = 1000
  await clock.advance(2000)
  await $.turn.start({ text: 'already answered', turnId: 'next-turn' })
  await clock.advance(1000)
  await clock.settle()
  expect(state.submissions.length).toBe(0)
  expect(state.acks[0].result).toBe('failed')
})

test('even a correct id and turn key cannot submit to a different displayed question', async ($, on) => {
  const { clock, state, target } = fixture(on)
  state.command.question = '다른 질문인가요?'
  await start($, clock)
  await complete($, clock, target.turnKey)
  await clock.advance(2000)
  await clock.settle()
  expect(state.submissions.length).toBe(0)
  expect(state.acks[0].result).toBe('failed')
})

test('a restored question survives soft wrapping and Markdown; its text never appears in outgoing requests', async ($, on) => {
  const { clock, state, target } = fixture(on)
  state.turns = 5
  state.command.turnKey = 'restored:5'
  state.command.question = '어느 자료를 사용…'
  state.lastAnswer = '문서 확인. **어느\n 자료를 사용해야 할까요?** 제 추천은 번역본입니다.'
  await $.session.measure({ context: { window: 100 }, rateLimits: [], changed: ['context'] })
  await clock.settle()
  await clock.advance(2000)
  await clock.settle()
  expect(state.polls[0]).toEqual({ ...target, turnKey: state.command.turnKey })
  expect(state.submissions.length).toBe(1)
  expect(state.acks[0].result).toBe('accepted')
  expect(JSON.stringify([state.polls, state.acks])).not.toContain('어느')
})

test('a changed session cannot consume a reply to the previous conversation', async ($, on) => {
  const { clock, state, target } = fixture(on)
  state.lag = 1000
  await start($, clock)
  await complete($, clock, target.turnKey)
  await clock.advance(2000)
  state.session = 'new-after-clear'
  await clock.advance(1000)
  await clock.settle()
  expect(state.submissions.length).toBe(0)
  expect(state.acks[0].sessionId).toBe('sess-1')
  expect(state.acks[0].result).toBe('failed')
})

test('reload can reach an already idle session, and an explicit drop is acknowledged as failure', async ($, on) => {
  const { clock, state } = fixture(on)
  state.turns = 4
  state.command.turnKey = 'restored:4'
  state.outcome = 'refused'
  await start($, clock)
  await clock.advance(2000)
  await clock.settle()
  expect(state.polls[0].turnKey).toBe('restored:4')
  expect(state.submissions.length).toBe(1)
  expect(state.acks[0].result).toBe('failed')
})

test('refuses leading slashes and shell commands; passes the user’s quoted path verbatim', async ($, on) => {
  const { clock, state, target } = fixture(on)
  await start($, clock)
  await complete($, clock, target.turnKey)
  for (const text of ['/clear', '!pwd', '/Users/me/project', '`/Users/me/project`']) {
    state.command.text = text
    state.command.requestId = 'id:' + text
    await clock.advance(2000)
    await clock.settle()
  }
  expect(state.acks.map(a => a.result)).toEqual(['failed', 'failed', 'failed', 'accepted'])
  expect(state.submissions.map(s => s.text)).toEqual(['`/Users/me/project`'])
})

test('exclamation punctuation alone is ordinary plain reply text', async ($, on) => {
  const { clock, state, target } = fixture(on)
  await start($, clock)
  await complete($, clock, target.turnKey)
  state.command.text = '!!'
  await clock.advance(2000)
  await clock.settle()
  expect(state.acks[0].result).toBe('accepted')
  expect(state.submissions[0].text).toBe('!!')
})

test('a synthetic successful result with no real user turn stays uncertain and never resubmits', async ($, on) => {
  const { clock, state, target } = fixture(on)
  state.outcome = 'echo'
  await start($, clock)
  await complete($, clock, target.turnKey)
  await clock.advance(2000)
  await clock.settle()
  expect(state.acks[0].result).toBe('uncertain')
  await clock.advance(4000)
  await clock.settle()
  expect(state.submissions.length).toBe(1)
})

test('repeated idle answers slow polling to twenty seconds; a waiting question restores two', async ($, on) => {
  const { clock, state, target, command } = fixture(on)
  const waiting = { ...command }
  state.command = { idle: true } as any
  await start($, clock)
  await complete($, clock, target.turnKey)
  const tick = async (n: number) => {
    for (let i = 0; i < n; i++) {
      await clock.advance(2000)
      await clock.settle()
    }
  }
  await tick(5)
  expect(state.polls.length).toBe(5)
  await tick(9)
  expect(state.polls.length).toBe(5)
  state.command = {} as any
  await tick(1)
  expect(state.polls.length).toBe(6)
  await tick(1)
  expect(state.polls.length).toBe(7)
  state.command = waiting
  await tick(1)
  expect(state.submissions.length).toBe(1)
})

test('a session stopped by an error takes the resume click once; an interrupted one never polls', async ($, on) => {
  const { clock, state, target } = fixture(on)
  state.command.question = 'achird:stopped'
  state.command.text = '멈춘 데서 이어서 진행해 줘.'
  state.command.turnKey = 'turn-2'
  await start($, clock)
  await $.turn.start({ text: 'original', turnId: 'turn-1' })
  await $.turn.complete({ answer: '', durationMs: 1, isAborted: true, turnId: 'turn-1', reason: 'aborted' })
  await clock.settle()
  await clock.advance(2000)
  await clock.settle()
  expect(state.polls.length).toBe(0)
  await $.turn.start({ text: 'original', turnId: 'turn-2' })
  await $.turn.complete({ answer: '', durationMs: 1, isAborted: false, turnId: 'turn-2', reason: 'error' })
  await clock.settle()
  await clock.advance(2000)
  await clock.settle()
  expect(state.submissions.map((s: any) => s.text)).toEqual([state.command.text])
  expect(state.acks).toEqual([{ ...target, turnKey: 'turn-2', requestId: 'ticket-1', result: 'accepted' }])
  await clock.advance(4000)
  await clock.settle()
  expect(state.submissions.length).toBe(1)
})

test('an answered turn does not accept the resume marker', async ($, on) => {
  const { clock, state, target } = fixture(on)
  state.command.question = 'achird:stopped'
  await start($, clock)
  await complete($, clock, target.turnKey)
  await clock.advance(2000)
  await clock.settle()
  expect(state.submissions.length).toBe(0)
})
