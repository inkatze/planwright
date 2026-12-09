import { expect, test } from 'claude-code/testing'

import { BAND, boot, digestText, done, PANE, ran, recordFor, SESSION, turn, WAKE, world } from './fixture'

// Minutes of mock clock at the redraw cadence: the default 5 s budget is
// real time, which a loaded runner can spend.
const SLOW = { timeoutMs: 30_000 }

const heldOf = async (ui: { find: (q: { type: string; text: RegExp }) => Promise<{ text?: string } | undefined> }) =>
  (await ui.find({ type: 'Text', text: /^◷ wake held/ }))?.text

// REQ-E1.3, REQ-M1.2: a pending event wakes an idle session within one redraw.
test('a fixture event submits the wake within one redraw while idle', async ($, on) => {
  const w = world(on)
  await boot($, w)
  expect(ran(w, 'mc-wake.sh', 'target')[0]).toContain('--mod')
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(10_000)
  expect(w.submitted).toEqual(['mission control (alpha): 1 event(s) pending.\n- pr-ready pr-7'])
  const marks = ran(w, 'mc-event.sh', 'mark')
  expect(marks).toHaveLength(1)
  expect(marks[0]?.slice(3)).toEqual(['--program', 'alpha', '--target', 'alpha', 'submitted', 'e1000.ab12'])
})

test('a busy session holds the wake, then gets it when the turn ends', async ($, on) => {
  const w = world(on)
  await boot($, w)
  await $.turn.start(turn('t1'))
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(30_000)
  expect(w.submitted).toEqual([])
  expect(ran(w, 'mc-event.sh', 'mark')).toEqual([])
  await $.turn.complete(done('t1'))
  await w.clock.settle()
  expect(w.submitted).toHaveLength(1)
})

// The record check runs beside the turn's-end wake: a session that released
// the name in that turn must not take a wake meant for its successor.
test('a turn that released the name takes no wake when it ends', async ($, on) => {
  const w = world(on)
  await boot($, w)
  await $.turn.start(turn('t1'))
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(5_000)
  w.set({ records: { [`${SESSION}.exit`]: 'exit' } })
  await $.turn.complete(done('t1'))
  await w.clock.settle()
  expect(w.submitted).toEqual([])
  expect(ran(w, 'mc-event.sh', 'mark')).toEqual([])
  expect(w.commandRuns).toEqual(['exit'])
})

test('a subagent turn does not hold the wake', async ($, on) => {
  const w = world(on)
  await boot($, w)
  await $.turn.start(turn('s1', 'agent-1'))
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(10_000)
  expect(w.submitted).toHaveLength(1)
})

// Prop pal animates here so the held line's stillness is the band's own.
test('a held wake is said, without motion, and clears once the wake is in', async ($, on) => {
  const w = world(on, { digest: digestText({ mascot: 2 }) })
  await boot($, w)
  await $.turn.start(turn('t1'))
  w.set({ digest: digestText({ pending: 1, mascot: 2 }), wake: WAKE })
  await w.clock.advance(10_000)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal', props: { ...BAND.props, isWorking: true } })
  const first = await heldOf(ui)
  await w.clock.advance(500)
  expect(first).toBeDefined()
  expect(await heldOf(ui)).toBe(first)
  await $.turn.complete(done('t1'))
  await w.clock.settle()
  expect(await heldOf(ui)).toBeUndefined()
  await ui.unmount()
})

// REQ-E1.4: the tick fires at its cadence and starts no turn with nothing due.
test('the tick fires at its cadence without a turn when nothing is due', SLOW, async ($, on) => {
  const w = world(on)
  await boot($, w)
  await w.clock.advance(299_000)
  expect(ran(w, 'mc-wake.sh', 'compose')).toEqual([])
  await w.clock.advance(1_000)
  expect(ran(w, 'mc-wake.sh', 'compose')).toHaveLength(1)
  await w.clock.advance(300_000)
  expect(ran(w, 'mc-wake.sh', 'compose')).toHaveLength(2)
  expect(w.submitted).toEqual([])
})

// REQ-E1.4: the push missed an event (its read failed); the tick finds it.
test('the tick submits its prompt when due and idle', SLOW, async ($, on) => {
  const w = world(on)
  await boot($, w)
  w.set({ digest: digestText({ extra: ['unreadable\tevents'] }), wake: WAKE })
  await w.clock.advance(290_000)
  expect(w.submitted).toEqual([])
  await w.clock.advance(10_000)
  expect(w.submitted).toEqual(['Failsafe tick. mission control (alpha): 1 event(s) pending.\n- pr-ready pr-7'])
})

test('the tick holds its prompt while the session is busy', SLOW, async ($, on) => {
  const w = world(on, { wake: WAKE })
  await boot($, w)
  await $.turn.start(turn('t1'))
  await w.clock.advance(300_000)
  expect(w.submitted).toEqual([])
})

test('the daemon pause holds the mod too', SLOW, async ($, on) => {
  const paused = digestText({ pending: 1 }).replace(/^rung\t.*$/m, 'rung\tpaused\tthe fleet daemon pause')
  const w = world(on, { wake: WAKE, digest: paused })
  await boot($, w)
  await w.clock.advance(300_000)
  expect(w.submitted).toEqual([])
})

test('a dropped wake is not marked, and is tried again', async ($, on) => {
  const w = world(on, { isDropped: true })
  await boot($, w)
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(10_000)
  expect(ran(w, 'mc-event.sh', 'mark')).toEqual([])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /dropped/ }))?.text).toBe(
    'Fault: the wake was dropped: a guard refused it',
  )
  await ui.unmount()
  w.set({ isDropped: false })
  await w.clock.advance(10_000)
  expect(w.submitted).toHaveLength(1)
  expect(ran(w, 'mc-event.sh', 'mark')).toHaveLength(1)
})

test('a wake whose events cannot be marked is held for one tick period', SLOW, async ($, on) => {
  const w = world(on, { markExit: 1 })
  await boot($, w)
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(10_000)
  expect(w.submitted).toHaveLength(1)
  expect(w.toasts.at(-1)).toMatch(/could not be marked/)
  await w.clock.advance(280_000)
  expect(w.submitted).toHaveLength(1)
  w.set({ markExit: 0 })
  await w.clock.advance(20_000)
  expect(w.submitted).toHaveLength(2)
})

test('a failed compose is named on the pane', async ($, on) => {
  const w = world(on, { composeExit: 1 })
  await boot($, w)
  w.set({ digest: digestText({ pending: 1 }) })
  await w.clock.advance(10_000)
  expect(w.submitted).toEqual([])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /the wake could not be composed/ })).toBeDefined()
  await ui.unmount()
})

// The operator queue's presence input (routed tower-comms delta).
test('an operator prompt records presence; another plugin prompt does not', async ($, on) => {
  const w = world(on)
  await boot($, w)
  const prompts = () => ran(w, 'mc-panel.sh', 'presence').filter(r => r.includes('--prompt'))
  await $.prompt.submit({ text: 'status?', origin: { kind: 'composer' }, wait: false })
  await w.clock.settle()
  expect(prompts()).toHaveLength(1)
  await $.prompt.submit({ text: 'hi', origin: { kind: 'plugin', name: 'other' }, wait: false } as never)
  await w.clock.settle()
  expect(prompts()).toHaveLength(1)
})

test('the presence marker is restamped every minute', SLOW, async ($, on) => {
  const w = world(on)
  await boot($, w)
  const refreshes = () => ran(w, 'mc-panel.sh', 'presence').filter(r => r.includes('--refresh')).length
  const first = refreshes()
  await w.clock.advance(60_000)
  expect(refreshes()).toBe(first + 1)
  // The relay reads the target's own lease, which the restamp carries.
  expect(ran(w, 'mc-panel.sh', 'presence').at(-1)).toEqual(expect.arrayContaining(['--target', 'alpha']))
})

// The health line compares every mission control's reading with the
// threshold it hands over at; a session that compacts carries none.
test('the restamp carries the context reading and the handover threshold', SLOW, async ($, on) => {
  const w = world(on, { digest: digestText({ holder: 'registry' }) })
  await boot($, w)
  await w.clock.advance(60_000)
  const last = ran(w, 'mc-panel.sh', 'presence').at(-1) ?? []
  expect(last.slice(last.indexOf('--context'))).toEqual(['--context', '42', '--threshold', '70'])
  w.set({ digest: digestText({ holder: 'attended' }) })
  await w.clock.advance(60_000)
  const attended = ran(w, 'mc-panel.sh', 'presence').at(-1) ?? []
  expect(attended.slice(attended.indexOf('--threshold'))).toEqual(['--threshold', '-'])
})

test('the restamp sends the context read at the restamp, not at the last redraw', SLOW, async ($, on) => {
  const w = world(on, { digest: digestText({ holder: 'registry', refresh: 600 }) })
  await boot($, w)
  w.set({ contextPercent: 77 })
  await w.clock.advance(60_000)
  const last = ran(w, 'mc-panel.sh', 'presence').at(-1) ?? []
  expect(last.slice(last.indexOf('--context'), last.indexOf('--context') + 2)).toEqual(['--context', '77'])
})

for (const [contextPercent, sent] of [
  [42.6, '43'],
  [104, '100'],
  [-3, '0'],
] as const) {
  test(`the restamp sends a reading of ${contextPercent} as ${sent}`, SLOW, async ($, on) => {
    const w = world(on, { contextPercent, digest: digestText({ holder: 'registry' }) })
    await boot($, w)
    await w.clock.advance(60_000)
    const last = ran(w, 'mc-panel.sh', 'presence').at(-1) ?? []
    expect(last.slice(last.indexOf('--context'), last.indexOf('--context') + 2)).toEqual(['--context', sent])
  })
}

for (const contextPercent of [undefined, Number.NaN]) {
  test(`the restamp sends no context for a reading of ${contextPercent}`, SLOW, async ($, on) => {
    const w = world(on, { contextPercent, digest: digestText({ holder: 'registry' }) })
    await boot($, w)
    await w.clock.advance(60_000)
    const last = ran(w, 'mc-panel.sh', 'presence').at(-1) ?? []
    expect(last.slice(last.indexOf('--context'), last.indexOf('--context') + 2)).toEqual(['--context', '-'])
  })
}

test('the session end hands the target back to the relay', async ($, on) => {
  const w = world(on)
  await boot($, w)
  await $.session.end({ reason: 'other', sessionId: 's1', resume: { id: 's1' } })
  const last = ran(w, 'mc-wake.sh', 'target').at(-1)
  expect(last).toEqual(expect.arrayContaining(['add', 'alpha']))
  expect(last).not.toContain('--mod')
})

test('a /clear keeps the target and starts the counts over', async ($, on) => {
  const w = world(on, { contextPercent: undefined, digest: digestText({ holder: 'registry' }) })
  await boot($, w)
  for (const id of ['t1', 't2']) {
    await $.turn.start(turn(id))
    await $.turn.complete(done(id))
  }
  const claims = ran(w, 'mc-wake.sh', 'target').length
  await $.session.end({ reason: 'clear', sessionId: 's1', resume: { id: 's1' } })
  expect(ran(w, 'mc-wake.sh', 'target')).toHaveLength(claims)
  for (const id of ['t3', 't4']) {
    await $.turn.start(turn(id))
    await $.turn.complete(done(id))
  }
  expect(ran(w, 'mc-event.sh', 'emit')).toEqual([])
})

test('a pruned event (mark exit 3) still counts as marked', async ($, on) => {
  const w = world(on, { markExit: 3 })
  await boot($, w)
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(10_000)
  expect(w.toasts).toEqual([])
  w.set({ wake: 'idle' })
  await w.clock.advance(10_000)
  expect(w.submitted).toHaveLength(1)
})

test('a failed claim stays on the pane and is retried until it lands', async ($, on) => {
  const w = world(on, { claimExit: 1 })
  await boot($, w)
  await w.clock.advance(10_000)
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /the wake target could not be claimed/ })).toBeDefined()
  const tries = ran(w, 'mc-wake.sh', 'target').length
  expect(tries).toBeGreaterThan(1)
  w.set({ claimExit: 0 })
  await w.clock.advance(10_000)
  await w.clock.advance(10_000)
  expect(ran(w, 'mc-wake.sh', 'target')).toHaveLength(tries + 1)
  expect(await ui.find({ type: 'Text', text: /could not be claimed/ })).toBeUndefined()
  await ui.unmount()
})

test('the presence marker keeps its lease under a slow redraw cadence', SLOW, async ($, on) => {
  const w = world(on, { digest: digestText({ refresh: 600 }) })
  await boot($, w)
  const refreshes = () => ran(w, 'mc-panel.sh', 'presence').filter(r => r.includes('--refresh')).length
  const first = refreshes()
  await w.clock.advance(240_000)
  expect(refreshes()).toBe(first + 4)
})

// A worker launched from a mission-control duty inherits the program
// variable, and with no target variable its default is the program's own
// name: the wakes of that program-named target must never reach it.
const WORKER = 'mc-alpha-worker-0123456789'

test('a worker session that inherited the program variable takes no wake', async ($, on) => {
  const w = world(on, { env: { PLANWRIGHT_MC_PROGRAM: 'alpha', PLANWRIGHT_WORKER_HANDLE: WORKER } })
  await boot($, w)
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(60_000)
  expect(w.submitted).toEqual([])
  expect(ran(w, 'mc-wake.sh', 'compose')).toEqual([])
  expect(ran(w, 'mc-wake.sh', 'target')).toEqual([])
  expect(ran(w, 'mc-panel.sh', 'activate')).toEqual([])
  expect(ran(w, 'mc-panel.sh', 'presence')).toEqual([])
})

test('a worker session never activates from a record, on the timer or at a turn or prompt', async ($, on) => {
  const w = world(on, {
    env: { PLANWRIGHT_WORKER_HANDLE: WORKER },
    records: { [SESSION]: recordFor('alpha') },
    digest: digestText({ pending: 1 }),
    wake: WAKE,
  })
  await boot($, w)
  await w.clock.advance(60_000)
  await $.prompt.submit({ text: 'next', origin: { kind: 'composer' }, wait: false })
  await $.turn.start(turn('t1'))
  await $.turn.complete(done('t1'))
  await w.clock.settle()
  expect(w.submitted).toEqual(['next'])
  expect(ran(w, 'mc-panel.sh', 'lookup')).toEqual([])
  expect(ran(w, 'mc-panel.sh', 'digest')).toEqual([])
  expect(ran(w, 'mc-panel.sh', 'ack')).toEqual([])
})

test('a worker session reloading a panel it carried stands it down without touching the target', async ($, on) => {
  const w = world(on)
  await boot($, w)
  const claims = ran(w, 'mc-wake.sh', 'target').length
  w.set({ env: { PLANWRIGHT_MC_PROGRAM: 'alpha', PLANWRIGHT_WORKER_HANDLE: WORKER } })
  await boot($, w)
  const composed = ran(w, 'mc-wake.sh', 'compose').length
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(60_000)
  expect(w.submitted).toEqual([])
  expect(ran(w, 'mc-wake.sh', 'compose')).toHaveLength(composed)
  expect(ran(w, 'mc-wake.sh', 'target')).toHaveLength(claims)
  expect(ran(w, 'mc-panel.sh', 'retire').at(-1)).toEqual(expect.arrayContaining(['--session', SESSION]))
})

test('an empty worker identity is no worker', async ($, on) => {
  const w = world(on, { env: { PLANWRIGHT_MC_PROGRAM: 'alpha', PLANWRIGHT_WORKER_HANDLE: '' } })
  await boot($, w)
  w.set({ digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(10_000)
  expect(w.submitted[0]).toBe('mission control (alpha): 1 event(s) pending.\n- pr-ready pr-7')
})

test('a session that activated the program-named target from its record still takes its wake', async ($, on) => {
  const w = world(on, { env: {} })
  await boot($, w)
  w.set({ records: { [SESSION]: recordFor('alpha') }, digest: digestText({ pending: 1 }), wake: WAKE })
  await w.clock.advance(20_000)
  expect(w.submitted[0]).toBe('mission control (alpha): 1 event(s) pending.\n- pr-ready pr-7')
  expect(ran(w, 'mc-wake.sh', 'compose')[0]).toEqual(expect.arrayContaining(['--program', 'alpha', 'alpha']))
})

test('a reload finds the program and target in the view once the variables are cleared', async ($, on) => {
  const w = world(on, { env: { PLANWRIGHT_MC_PROGRAM: 'alpha', PLANWRIGHT_MC_TARGET: 'mc-main' } })
  await boot($, w)
  const before = ran(w, 'mc-wake.sh', 'target').length
  await boot($, w)
  const claims = ran(w, 'mc-wake.sh', 'target')
  expect(claims).toHaveLength(before + 1)
  expect(claims.at(-1)).toEqual(expect.arrayContaining(['alpha', 'mc-main', '--mod']))
})
