import type { EngineInterface, Register } from 'claude-code'

import { measureBody, startBody, toolBody, turnCompleteBody, turnStartBody } from './shape.ts'

const BASE = 'http://127.0.0.1:52733/achird/mod/'
const TOKEN_REL = '/Library/Application Support/achird notch/hook-token'
const MAX_IN_FLIGHT = 8
const REPLY_INTERVAL = 2000
// The app can learn of a question a little after the turn ends, so only repeated idle answers slow polling.
const IDLE_GRACE = 5
// Stands in for the answer of a turn that stopped on an error (ClaudeReplyDelivery.stoppedMarker)
const STOPPED = 'achird:stopped'
const IDLE_SKIP = 9 // with REPLY_INTERVAL: one poll every 20 seconds

// Module variables: a reload starts over and re-reads the token
let token: string | undefined
let inFlight = 0
type Target = { sessionId: string; hostSessionId: string; turnKey: string }
type Ack = Target & { requestId: string; result: 'accepted' | 'failed' | 'uncertain' }
let hostId: string | null | undefined
let completed: { sessionId: string; turnKey: string; answerTail: string } | undefined
let generation = 0
// undefined on initial attach, null between conversations/after a fresh prompt.
let activeTurn: string | null | undefined
let polling = false
let idleReplies = 0
let skipTicks = 0
let submitting: { turn: NonNullable<typeof completed>; text: string; observedStart: boolean } | undefined
let ackDue: Ack | undefined
let lastAck: Ack | undefined

function invalidate() {
  generation++
  completed = undefined
  idleReplies = skipTicks = 0
}

// The app displays normalized Markdown and may truncate the preview with an ellipsis.
function plainText(text: string) {
  return text.normalize('NFC').replace(/(\*\*|__|`+)([\s\S]+?)\1/g, '$2')
    .replace(/^[*_]+|[*_]+$/g, '').replace(/\s+/g, ' ').trim()
}

function containsQuestion(answerTail: string, question: unknown) {
  if (typeof question !== 'string') return false
  const match = plainText(question).replace(/…$/, '')
  return match.length > 0 && answerTail.includes(match)
}

function isPlainReply(text: unknown): text is string {
  if (typeof text !== 'string' || !text.trim() || /[\p{Cc}\u2028\u2029]/u.test(text)) return false
  const trimmed = text.trim()
  return !trimmed.startsWith('/') &&
    !(trimmed.startsWith('!') && /[^\p{P}\s]/u.test(trimmed.slice(1)))
}

// A prompt hook can synthesize {text} without forwarding. Look for a new matching user turn
// if the engine resolves before our turn.start callback, and never infer delivery from an echo.
async function enteredTranscript($: EngineInterface, sessionId: string, turnsBefore: number, question: string, text: string) {
  if (!Number.isSafeInteger(turnsBefore) || await $.session.id() !== sessionId || await $.session.turns() <= turnsBefore) return false
  const messages = await $.session.messages()
  const user = messages[messages.length - 1]
  const before = messages[messages.length - 2]
  if (user?.role !== 'user' || user.text !== text) return false
  return question === STOPPED || before?.role === 'assistant' &&
    containsQuestion(plainText(before.text.slice(-16384)), question)
}

// Runs from $.clock.after, never inside a hook, so a slow or hung app cannot hold up a tool call.
// Errors stay here: app off, token file missing and the like mean "send nothing".
async function send($: EngineInterface, event: string, build: (sessionId: string) => object) {
  if (inFlight >= MAX_IN_FLIGHT) return
  inFlight++
  try {
    if (token === undefined) {
      const home = await $.env.get('HOME')
      if (!home) return
      token = String(await $.fs.read(home + TOKEN_REL)).trim()
    }
    if (token === '') {
      token = undefined
      return
    }
    const res = await $.http.fetch(BASE + event, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-achird-token': token },
      body: JSON.stringify(build(await $.session.id())),
    })
    // The app made a new token: read the file again next time
    if (res.status === 401) token = undefined
    return res
  } catch {
    // stay silent
  } finally {
    inFlight--
  }
}

// Only a host-confirmed click on this exact question can reach prompt.submit.
async function pollReply($: EngineInterface) {
  if (polling || !hostId || (!completed && !ackDue)) return
  if (!ackDue && skipTicks > 0) {
    skipTicks--
    return
  }
  polling = true
  try {
    if (ackDue) {
      const ack = ackDue
      const res = await send($, 'reply.ack', () => ack)
      if (res?.ok || res?.status === 404 || res?.status === 409) ackDue = undefined
      return
    }
    const turn = completed
    if (!turn || await $.session.id() !== turn.sessionId || completed !== turn) return
    const target: Target = { sessionId: turn.sessionId, turnKey: turn.turnKey, hostSessionId: hostId }
    const res = await send($, 'reply.poll', () => target)
    if (!res?.ok || !res.text) return
    const command = JSON.parse(res.text)
    // An app without this field never sends it, so polling stays at two seconds there
    if (command?.idle !== true) idleReplies = 0
    else if (++idleReplies >= IDLE_GRACE) skipTicks = IDLE_SKIP
    if (typeof command?.requestId !== 'string' || !command.requestId || command.turnKey !== turn.turnKey) return
    const { requestId, text, question } = command
    if (lastAck && lastAck.sessionId === target.sessionId && lastAck.turnKey === target.turnKey &&
        (lastAck.requestId === requestId || lastAck.result !== 'failed')) {
      ackDue = { ...lastAck, requestId, result: lastAck.requestId === requestId ? lastAck.result : 'failed' }
      return
    }
    let result: Ack['result'] = 'failed'
    if (containsQuestion(turn.answerTail, question) && isPlainReply(text) &&
        completed === turn) {
      const turnsBefore = await $.session.turns().catch(() => Number.NaN)
      if (await $.session.id() === turn.sessionId && completed === turn) {
        const attempt = { turn, text, observedStart: false }
        submitting = attempt
        try {
          const accepted = await $.prompt.submit({ text, asUser: true })
          if (typeof accepted?.drop === 'string') result = 'failed'
          else if (accepted?.text === text &&
            (attempt.observedStart || await enteredTranscript($, turn.sessionId, turnsBefore, question, text))) result = 'accepted'
          else result = 'uncertain'
        } catch {
          // A hook can throw after forwarding. Never resend a possibly accepted prompt.
          result = 'uncertain'
        } finally {
          submitting = undefined
        }
      }
    }
    lastAck = { ...target, requestId, result }
    ackDue = lastAck
    const ack = lastAck
    const receipt = await send($, 'reply.ack', () => ack)
    if (receipt?.ok || receipt?.status === 404 || receipt?.status === 409) ackDue = undefined
  } catch {
    // An offline app or malformed response has no effect on this conversation.
  } finally {
    polling = false
  }
}

async function startReplies($: EngineInterface) {
  const initial = generation
  if (hostId !== undefined) return
  const host = await $.env.get('CLAUDE_CODE_HOST_SESSION_ID')
  if (hostId !== undefined) return
  if (!host || !/^local_[A-Za-z0-9-]{1,64}$/.test(host)) {
    hostId = null
    return
  }
  hostId = host
  $.clock.every(REPLY_INTERVAL, () => pollReply($))
  // Reloading a mod can attach it to an idle session after the last turn.complete.
  if (initial !== 0 || generation !== initial) return
  const sessionId = await $.session.id()
  const turns = await $.session.turns()
  if (!Number.isSafeInteger(turns) || turns <= 0) return
  const messages = await $.session.messages()
  const last = messages[messages.length - 1]
  if (last?.role === 'assistant' && last.text && !last.toolUses.length &&
      await $.session.id() === sessionId && generation === initial) {
    completed = { sessionId, turnKey: 'restored:' + turns, answerTail: plainText(last.text.slice(-16384)) }
  }
}

async function finishTurn($: EngineInterface, turnKey: string, answerTail: string, at: number) {
  if (hostId === undefined) await startReplies($)
  if (!hostId) return
  const sessionId = await $.session.id()
  if (generation === at && (!completed || completed.turnKey !== turnKey)) completed = { sessionId, turnKey, answerTail }
}

async function announce($: EngineInterface, cwd: string) {
  const host = await $.env.get('CLAUDE_CODE_HOST_SESSION_ID')
  const model = await $.session.model()
  await send($, 'session.start', id => startBody(id, host, cwd, model))
  const usage = await $.session.usage()
  await send($, 'session.measure', id => measureBody(id, usage))
}

export const register: Register = (on) => {
  on('session.start', async ($, e, next) => {
    $.clock.after(0, () => announce($, e.cwd).catch(() => {}))
    $.clock.after(0, () => startReplies($).catch(() => {}))
    return next(e)
  })

  on('session.measure', async ($, e, next) => {
    if (hostId === undefined) $.clock.after(0, () => startReplies($).catch(() => {}))
    $.clock.after(0, () => send($, 'session.measure', id => measureBody(id, e)))
    return next(e)
  })

  on('tool.call', async ($, e, next) => {
    $.clock.after(0, () => send($, 'tool.call', id => toolBody(id, e as Record<string, unknown>)))
    return next(e)
  })

  on('turn.start', async ($, e, next) => {
    if (e.agentId === undefined) {
      if (submitting && completed === submitting.turn && e.text === submitting.text) submitting.observedStart = true
      invalidate()
      activeTurn = e.turnId
      $.clock.after(0, () => send($, 'turn.start', id => turnStartBody(id)))
    }
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) {
      // A turn the person interrupted is not offered for resuming; one that hit an error is.
      if (e.reason && !e.isAborted && (activeTurn === undefined || activeTurn === e.turnId)) {
        const at = generation
        const key = e.turnId
        const answerTail = e.reason === 'answer' ? plainText((e.answer ?? '').slice(-16384)) : STOPPED
        $.clock.after(0, () => finishTurn($, key, answerTail, at).catch(() => {}))
      }
      $.clock.after(0, () => send($, 'turn.complete', id => turnCompleteBody(id, e)))
    }
    return next(e)
  })

  on('prompt.submit', ($, e, next) => {
    if (e.origin?.kind === 'plugin' && e.origin.name === 'achird-bridge') {
      if (e.command || !submitting || completed !== submitting.turn) return { drop: 'This reply is for an earlier question.' }
    } else if (!e.isMeta) {
      invalidate()
      activeTurn = null
    }
    return next(e)
  })

  on('session.end', ($, e, next) => {
    invalidate()
    activeTurn = null
    return next(e)
  })
}
