import { expect, test } from 'claude-code/testing'
import type { Engine } from 'claude-code/testing'

import { parseDigest } from './digest'
import { BAND, bandOf, boot, digestText, PANE, REVIEWS, world } from './fixture'
import { mascotState } from './panel'

// The panel where the core writes its status lines (core-rewrite REQ-C1.9).

const READ = ' · read 25 Dec 14:05'
const QUESTION = `core-line\twaiting\tA question for you: May the docs move?${READ}`
const READY = `core-line\tready\tReady to merge: Add the widget (#7 in acme/widgets)${READ}\tacme/widgets#7`
const UNIT = `core-line\tunit\tShow the panel's lines: reviewing the work, at the step self review${READ}`
const LINES = ['core\tok', QUESTION, READY, UNIT, `core-line\tunit\tA one-off change: what it is doing is unknown${READ}`]
const UNKNOWN = {
  waiting: `core-line\tunknown\twaiting\tNot every question is on record${READ}`,
  ready: `core-line\tunknown\tready\tWhat is ready to merge is not on record${READ}`,
  unit: `core-line\tunknown\tunit\tNot every session is on record${READ}`,
}
const DOUBTED = `Whether this is ready to merge is not known, the last look at the pull requests does not show it: Add the widget (#7 in acme/widgets)${READ}`
const SHELL = /^(flight|finished|waiting|merge-ready|merge-command|queued|approvals|health)\t.*\n/gm

const core = (...rows: string[]) => digestText({ extra: rows }).replace(SHELL, '')
const mine = (n: number, title: string, o: { state?: string; ci?: string; threads?: number; reviewed?: string } = {}) =>
  `review-mine\tacme/widgets\t${n}\t${o.state ?? 'ready'}\t${o.ci ?? 'green'}\t${o.threads ?? 0}\t${o.reviewed ?? 'yes'}\t-\t${title}`
const reviews = (...rows: string[]) => ['reviews\tok\t120', `review-count\tmine\t${rows.length}`, 'review-count\twaiting\t0', ...rows]
const GREEN = reviews(mine(7, 'Add the widget'))

type Ui = { findAll: (q: { type: string }) => Promise<{ text?: string }[]> }
const textsOf = async (ui: Ui) => (await ui.findAll({ type: 'Text' })).map(t => t.text ?? '').filter(t => t.trim() !== '')
// The rows drawn under a card's title, up to the next card.
const under = (texts: string[], title: string, next: string) => texts.slice(texts.indexOf(title) + 1, texts.indexOf(next))

const WIDE = { ...PANE, props: { ...PANE.props, bodyColumns: 160 } } as const
const NOTHING = /^Nothing (waits|in flight|needs|is in)|Nothing needs you|Nothing is in progress|Waiting on you none/

async function pane($: Engine): Promise<string[]> {
  const ui = await $.ui.mount({ ...WIDE, surface: 'terminal' })
  const texts = await textsOf(ui)
  await ui.unmount()
  return texts
}
async function band($: Engine): Promise<string> {
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  const text = await bandOf(ui)
  await ui.unmount()
  return text
}

test("the pane shows the core's line for each unit, waiting item and ready pull request, on every surface", async ($, on) => {
  const w = world(on, { digest: core(...LINES, ...GREEN) })
  await boot($, w)
  for (const surface of ['terminal', 'desktop', 'vscode', 'mobile'] as const) {
    const ui = await $.ui.mount({ ...WIDE, surface })
    const texts = await textsOf(ui)
    expect(under(texts, 'Waiting on you', 'In flight')).toEqual([
      `A question for you: May the docs move?${READ}`,
      `Ready to merge: Add the widget (#7 in acme/widgets)${READ}`,
    ])
    expect(under(texts, 'In flight', 'Pull requests')).toEqual([
      `Show the panel's lines: reviewing the work, at the step self review${READ}`,
      `A one-off change: what it is doing is unknown${READ}`,
    ])
    await ui.unmount()
  }
})

test("with the core's lines the pane has no session handle, scope, count or health line", async ($, on) => {
  const w = world(on, {
    // The shell's own records beside the core's lines are not drawn.
    digest: digestText({
      extra: [
        ...LINES,
        ...GREEN,
        'merge-ready\t1\tall',
        'merge-command\tacme/widgets\t7\tthe merge command for 7',
        'queued\tw-one\tShell question?',
        'health\tinbox\t3\t2h\t3 inbox items are old',
      ],
      finished: 4,
    }).replace('relaunch w-one\trelaunch', 'relaunch w-one\t'),
  })
  await boot($, w)
  const texts = await pane($)
  expect(texts.filter(t => /w-one|w-two|alpha:|flight:|task-3|the merge command for 7|Shell question|Health|inbox/.test(t))).toEqual([])
  expect(texts.filter(t => /\([0-9?+]+\)|\b[0-9]+ (of|other|finished|question|session|waiting|ready|more)|Sessions running|Checks per hour|resets/.test(t))).toEqual([])
  expect(await band($)).toMatch(/^\? something waits on you · a pull request is ready to merge · 5-hour 31%/)
})

test("the cards, their order and their colours are the same with the core's lines", async ($, on) => {
  const w = world(on, { digest: digestText({ extra: REVIEWS }) })
  await boot($, w)
  const cards = async () => {
    const ui = await $.ui.mount({ ...WIDE, surface: 'terminal' })
    const bold = (await ui.findAll({ type: 'Text' })).filter(t => t.props.bold === true)
    const got = bold.map(t => [(t.text ?? '').replace(/ \([0-9]+\)/, ''), t.props.backgroundColor, t.props.color])
    await ui.unmount()
    return got
  }
  const before = await cards()
  w.set({ digest: core(...LINES, ...REVIEWS) })
  await w.clock.advance(10_000)
  expect(await cards()).toEqual(before)
})

test('with no lines from the core nothing waits and nothing is in flight', async ($, on) => {
  const w = world(on, { digest: core('core\tok', ...reviews()) })
  await boot($, w)
  const texts = await pane($)
  expect(texts).toContain('Nothing is in progress. Nothing needs you right now.')
  expect(texts).toContain('Nothing waits on you.')
  expect(texts).toContain('Nothing in flight.')
  expect(texts).toContain('Waiting on you none · OK')
  expect(await band($)).toMatch(/^all clear/)
})

test('one waiting item or ready pull request alone is said to need the operator', async ($, on) => {
  const w = world(on, { digest: core('core\tok', QUESTION, ...reviews()) })
  await boot($, w)
  const asked = await pane($)
  expect(asked).toContain('Nothing is in progress. Something waits for your answer.')
  expect(asked).toContain('Waiting on you listed below · ACT')
  expect(await band($)).toMatch(/^\? something waits on you/)
  w.set({ digest: core('core\tok', READY, ...GREEN) })
  await w.clock.advance(10_000)
  const ready = await pane($)
  expect(ready).toContain('Nothing is in progress. A pull request is ready for you to merge.')
  expect(ready).toContain('Waiting on you listed below · ACT')
  expect(await band($)).toMatch(/^a pull request is ready to merge/)
})

test('what the records do not tell is never said to be nothing', async ($, on) => {
  const w = world(on, { digest: core('core\tok', UNKNOWN.waiting, UNKNOWN.ready, UNKNOWN.unit, ...reviews()) })
  await boot($, w)
  const texts = await pane($)
  expect(texts.filter(t => NOTHING.test(t))).toEqual([])
  expect(texts).toContain('Whether work is in progress is not fully known. Whether anything needs you is not known.')
  expect(texts).toContain('Waiting on you unknown · UNKNOWN')
  expect(under(texts, 'Waiting on you', 'In flight')).toEqual([`Not every question is on record${READ}`, `What is ready to merge is not on record${READ}`])
  expect(under(texts, 'In flight', 'Pull requests')).toEqual([`Not every session is on record${READ}`])
  expect(await band($)).toMatch(/^\? waiting unknown/)
  for (const kind of ['waiting', 'ready'] as const) {
    w.set({ digest: core('core\tok', UNKNOWN[kind], ...reviews(mine(8, 'Fix the gadget', { ci: 'red' }))) })
    await w.clock.advance(10_000)
    const one = await pane($)
    expect(one).toContain('Nothing is in progress. Whether anything needs you is not known.')
    expect(one).toContain('Waiting on you unknown · UNKNOWN')
    expect(under(one, 'Pull requests', 'Waiting on my review')).toEqual(['Unknown whether any needs you.'])
    expect(await band($)).toMatch(/^\? waiting unknown/)
  }
  w.set({ digest: core('core\tok', UNKNOWN.unit, ...reviews()) })
  await w.clock.advance(10_000)
  expect(await pane($)).toContain('Whether work is in progress is not fully known. Nothing needs you right now.')
  expect(await band($)).toMatch(/^\? work in progress unknown/)
  w.set({ digest: core(...LINES, UNKNOWN.waiting) })
  await w.clock.advance(10_000)
  expect(await pane($)).toContain(
    'Open work is listed below. Something waits for your answer, and a pull request is ready for you to merge. Whether anything else needs you is not known.',
  )
  // One known to be ready does not hide that a question may wait.
  w.set({ digest: core('core\tok', READY, UNKNOWN.waiting) })
  await w.clock.advance(10_000)
  expect(await band($)).toMatch(/^\? waiting unknown · a pull request is ready to merge/)
})

test('a pull request that needs the operator is never said to be nothing', async ($, on) => {
  const w = world(on, { digest: core('core\tok', ...reviews(mine(8, 'Fix the gadget'))) })
  await boot($, w)
  const asked = reviews().map(r => r.replace('waiting\t0', 'waiting\t1')).concat('review-waiting\tacme/widgets\t12\tready\tdave\t5400\tRework the docs')
  for (const digest of [core('core\tok', ...reviews(mine(8, 'Fix the gadget'))), core('core\tok', ...asked)]) {
    w.set({ digest })
    await w.clock.advance(10_000)
    const texts = await pane($)
    expect(texts).toContain('Nothing is in progress. A pull request needs you.')
    expect(texts).toContain('Waiting on you listed below · ACT')
    expect(under(texts, 'Waiting on you', 'In flight')).toEqual(['A pull request needs you.'])
    expect(await band($)).toMatch(/^a pull request needs you/)
  }
  const NO_REVIEW = 'Nothing waiting on your review.'
  const seen: string[][] = []
  const wanted: string[][] = []
  // Each with what it still shows there is none of.
  for (const [name, rows, ...none] of [
    ['mine cut short', reviews().map(r => r.replace('mine\t0', 'mine\t9')), NO_REVIEW],
    ['mine not counted', reviews().filter(r => !r.startsWith('review-count\tmine')), NO_REVIEW],
    ['waiting not counted', reviews().filter(r => !r.startsWith('review-count\twaiting')), 'None of yours is open.'],
    ['old', reviews().map(r => r.replace('ok\t120', 'ok\t600'))],
    ['of no known age', reviews().map(r => r.replace('ok\t120', 'ok\t-'))],
    ['unavailable', ['reviews\tunavailable\tgh is not installed']],
    ['missing', []],
  ] as [string, string[], ...string[]][]) {
    w.set({ digest: core('core\tok', ...rows) })
    await w.clock.advance(10_000)
    const texts = await pane($)
    seen.push([name, ...texts.filter(t => NOTHING.test(t) || /^None of yours|^Nothing waiting/.test(t)).filter(t => !/^Nothing in flight|^Nothing is in progress\. Whether/.test(t))])
    wanted.push([name, ...none])
    expect(texts).toContain('Nothing is in progress. Whether anything needs you is not known.')
    expect(texts).toContain('Waiting on you unknown · UNKNOWN')
    expect(under(texts, 'Waiting on you', 'In flight')).toEqual(['Unknown whether a pull request needs you.'])
    expect(await band($)).toMatch(/^\? pull requests unknown/)
  }
  expect(seen).toEqual(wanted)
})

test('a ready pull request the reviews snapshot contradicts is not said to be ready', async ($, on) => {
  const w = world(on, { digest: core('core\tok', READY, ...GREEN) })
  await boot($, w)
  expect(await pane($)).toContain(`Ready to merge: Add the widget (#7 in acme/widgets)${READ}`)
  for (const [name, rows] of Object.entries({
    draft: reviews(mine(7, 'Add the widget', { state: 'draft' })),
    red: reviews(mine(7, 'Add the widget', { ci: 'red' })),
    running: reviews(mine(7, 'Add the widget', { ci: 'running' })),
    'no check yet': reviews(mine(7, 'Add the widget', { ci: 'none' })),
    'a head nobody reviewed': reviews(mine(7, 'Add the widget', { reviewed: 'no' })),
    'an open thread': reviews(mine(7, 'Add the widget', { threads: 1 })),
    'no longer open': reviews(mine(8, 'Fix the gadget')),
  })) {
    w.set({ digest: core('core\tok', READY, ...rows) })
    await w.clock.advance(10_000)
    const texts = await pane($)
    expect([name, under(texts, 'Waiting on you', 'In flight')]).toEqual([name, [DOUBTED]])
    expect([name, texts.filter(t => /ready for you to merge|^Ready to merge/.test(t))]).toEqual([name, []])
    expect([name, (await band($)).startsWith('? waiting unknown')]).toEqual([name, true])
  }
  // A list cut short, or none, proves nothing about what it leaves out.
  for (const rows of [reviews(mine(8, 'Fix the gadget')).map(r => r.replace('mine\t1', 'mine\t9')), ['reviews\tunavailable\tgh is not installed'], []]) {
    w.set({ digest: core('core\tok', READY, ...rows) })
    await w.clock.advance(10_000)
    expect(await pane($)).toContain(`Ready to merge: Add the widget (#7 in acme/widgets)${READ}`)
  }
})

test('letter case does not tell two pull requests apart', async ($, on) => {
  const upper = `core-line\tready\tReady to merge: Add the widget (#7 in Acme/Widgets)${READ}\tAcme/Widgets#7`
  const w = world(on, { digest: core('core\tok', upper, ...GREEN) })
  await boot($, w)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toEqual(['No other of yours needs you.'])
  w.set({ digest: core('core\tok', upper, ...reviews(mine(7, 'Add the widget', { ci: 'red' })).map(r => r.replace('mine\t1', 'mine\t9'))) })
  await w.clock.advance(10_000)
  expect(under(await pane($), 'Waiting on you', 'In flight')).toEqual([DOUBTED.replace('acme/widgets', 'Acme/Widgets')])
})

test('a ready line the snapshot does not bear out is doubted, whatever its words', async ($, on) => {
  const doubt = 'Whether this is ready to merge is not known, the last look at the pull requests does not show it: '
  const w = world(on, { digest: core('core\tok') })
  await boot($, w)
  const red = mine(7, 'Add the widget', { ci: 'red' })
  const seen: string[][] = []
  const wanted: string[][] = []
  for (const [name, line, rows, want] of [
    ['naming none', 'core-line\tready\tReady to merge: Add the widget', GREEN, `${doubt}Add the widget`],
    ['in other words', 'core-line\tready\tThe widget can land\tacme/widgets#7', reviews(red), `${doubt}The widget can land`],
    ['listed twice', 'core-line\tready\tReady to merge: Add the widget\tacme/widgets#7', reviews(mine(7, 'Add the widget'), red), `${doubt}Add the widget`],
  ] as const) {
    w.set({ digest: core('core\tok', line, ...rows) })
    await w.clock.advance(10_000)
    seen.push([name, ...under(await pane($), 'Waiting on you', 'In flight')])
    wanted.push([name, want])
  }
  expect(seen).toEqual(wanted)
})

test("a core that cannot be read is said as unknown with why, never as nothing", async ($, on) => {
  const w = world(on, { digest: core("core\tunread\tplanwright's core program is older than this panel") })
  await boot($, w)
  const texts = await pane($)
  expect(texts).toContain("What is going on is unknown: planwright's core program is older than this panel.")
  expect(texts).toContain('Waiting on you unknown · UNKNOWN')
  expect(under(texts, 'Waiting on you', 'In flight')).toEqual(['Unknown whether anything waits on you.'])
  expect(texts).toContain('Unknown what is in progress.')
  expect(texts.filter(t => NOTHING.test(t))).toEqual([])
  expect(await band($)).toMatch(/^\? waiting unknown/)
})

test('lines already read stay, with their own time, while a later read fails', async ($, on) => {
  const w = world(on, { digest: core(...LINES) })
  await boot($, w)
  const failures = {
    "planwright's own records cannot be read": { digest: core("core\tunread\tplanwright's own records cannot be read"), digestExit: 0 },
    'the latest reading failed': { digest: '', digestExit: 1 },
  }
  for (const [why, failure] of Object.entries(failures)) {
    w.set(failure)
    for (let i = 0; i < 2; i++) {
      await w.clock.advance(10_000)
      const texts = await pane($)
      expect(texts).toContain(`What is going on is unknown: ${why}. The lines below are from the last read.`)
      expect(texts).toContain('Waiting on you unknown · UNKNOWN')
      expect(texts).toContain(`A question for you: May the docs move?${READ}`)
      expect(texts).toContain('Unknown whether anything else waits on you.')
      expect(texts).toContain(`A one-off change: what it is doing is unknown${READ}`)
      const strip = await band($)
      expect(strip).toMatch(/^\? waiting unknown/)
      expect(strip).not.toMatch(/something waits|ready to merge/)
    }
  }
  w.set({ digest: core('core\tok', ...reviews()), digestExit: 0 })
  await w.clock.advance(10_000)
  expect(await pane($)).toContain('Nothing waits on you.')
  w.set({ digest: '', digestExit: 1 })
  await w.clock.advance(10_000)
  expect((await pane($)).filter(t => NOTHING.test(t))).toEqual([])
})

test('a pull request the core names ready is not listed again', async ($, on) => {
  const both = reviews(mine(7, 'Add the widget'), mine(8, 'Fix the gadget'))
  const w = world(on, { digest: core(...LINES, ...both) })
  await boot($, w)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toEqual(['Needs you', '#8 Fix the gadget · waiting for your sign-off'])
  // Whether #8 is ready is the core's to say, so unread it is not judged.
  w.set({ digest: core("core\tunread\tplanwright's own records cannot be read", ...both) })
  await w.clock.advance(10_000)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toEqual(['Unknown whether any needs you.'])
})

test('with no listed pull request needing the operator, a list cut short is unknown', async ($, on) => {
  const digest = core('core\tok', QUESTION, UNIT, ...REVIEWS)
  const w = world(on, { digest })
  await boot($, w)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toEqual(['Unknown whether any needs you.'])
  w.set({ digest: digest.replace('review-count\tmine\t9', 'review-count\tmine\t2') })
  await w.clock.advance(10_000)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toEqual(['No other of yours needs you.'])
})

test('a list that is not whole says so beside what it shows', async ($, on) => {
  const cut = (rows: string[], kind: string, to: number) => rows.map(r => r.replace(new RegExp(`(review-count\t${kind}\t).*`), `$1${to}`))
  const w = world(on, { digest: core('core\tok', ...cut(reviews(mine(8, 'Fix the gadget')), 'mine', 9)) })
  await boot($, w)
  const texts = await pane($)
  const needs = ['Needs you', '#8 Fix the gadget · waiting for your sign-off', 'Unknown whether another needs you.']
  const seen = [under(texts, 'Pull requests', 'Waiting on my review'), under(texts, 'Waiting on you', 'In flight')]
  w.set({ digest: core('core\tok', ...cut(reviews(), 'waiting', 2)) })
  await w.clock.advance(10_000)
  seen.push(under(await pane($), 'Waiting on my review', 'Recent decisions'))
  expect(seen).toEqual([needs, ['A pull request needs you.', 'Unknown whether another does.'], ['Some wait, none listed.']])
})

test('many units are cut with a word, and none that is unknown', async ($, on) => {
  const units = Array.from({ length: 30 }, (_, i) => `core-line\tunit\tUnit ${i}`)
  const w = world(on, { digest: core('core\tok', ...units, UNKNOWN.unit, ...reviews()) })
  await boot($, w)
  const rows = under(await pane($), 'In flight', 'Pull requests')
  expect(rows.slice(0, 2)).toEqual(['Unit 0', 'Unit 1'])
  expect(rows.slice(-2)).toEqual([`Not every session is on record${READ}`, 'and more, not listed here'])
  expect(rows.length).toBeLessThan(units.length)
})

test('a long line goes on indented, so none of its rows reads as another line', async ($, on) => {
  const long = 'May the docs move to the new site before the release is out? Nothing waits on you.'
  const asked = `core-line\twaiting\tA question for you: ${long}`
  const w = world(on, { digest: core('core\tok', asked, `core-line\tunit\t${long}`, ...reviews(mine(8, long))) })
  await boot($, w)
  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 40 }, surface: 'terminal' })
  const texts = await textsOf(ui)
  await ui.unmount()
  for (const [title, next, first] of [
    ['Waiting on you', 'In flight', 'A question for you'],
    ['In flight', 'Pull requests', 'May the docs'],
    ['Pull requests', 'Waiting on my review', 'Needs you'],
  ] as const) {
    const [head, ...rest] = under(texts, title, next)
    expect(head).toMatch(new RegExp(`^${first}`))
    expect(rest.length).toBeGreaterThan(1)
    expect(rest.filter(r => !/^(  \S|#8 )/.test(r) || r.length > 38)).toEqual([])
  }
})

test("a ready pull request waiting on the operator's review is ready unless it is a draft", async ($, on) => {
  const asked = (state: string) =>
    reviews().map(r => r.replace('waiting\t0', 'waiting\t1')).concat(`review-waiting\tacme/widgets\t7\t${state}\tdave\t5400\tAdd the widget`)
  const w = world(on, { digest: core('core\tok', READY, ...asked('ready')) })
  await boot($, w)
  expect(under(await pane($), 'Waiting on you', 'In flight')).toEqual([`Ready to merge: Add the widget (#7 in acme/widgets)${READ}`])
  w.set({ digest: core('core\tok', READY, ...asked('draft')) })
  await w.clock.advance(10_000)
  expect(under(await pane($), 'Waiting on you', 'In flight')).toEqual([DOUBTED])
})

test('decisions that name only a session are said to be there', async ($, on) => {
  const decided = digestText({ extra: LINES }).replace(/^(decision\t[^\t]*\t[^\t]*)\t.*$/gm, '$1\t')
  const w = world(on, { digest: decided })
  await boot($, w)
  expect(under(await pane($), 'Recent decisions', 'Limits and upkeep')).toEqual(['None that can be shown.'])
})

test("a handover due is said without its count beside the core's lines", async ($, on) => {
  const w = world(on, { digest: digestText({ holder: 'registry', extra: LINES }).replace(SHELL, ''), contextPercent: 80 })
  await boot($, w)
  expect((await pane($)).filter(t => /^Handover due/.test(t))).toEqual(['Handover due'])
})

test("the mascot follows the core's lines", () => {
  const at = (...rows: string[]) =>
    mascotState({
      program: 'alpha', target: 'alpha', digest: parseDigest(core(...rows)), contextPercent: null, rateLimits: [], compactions: 0,
      wakes: 0, ticks: 0, lastTickAt: null, handover: null, isFallback: false, fault: null, frame: 0,
    })
  expect(at(...LINES)).toBe('circling')
  expect(at('core\tok', UNIT)).toBe('cruising')
  expect(at('core\tok')).toBe('taxiing')
  expect(at('core\tunread\twhy')).toBe('bumpy')
  for (const row of Object.values(UNKNOWN)) expect(at('core\tok', row)).toBe('bumpy')
})

test('the mascot says that work is open, not that a session works', async ($, on) => {
  const w = world(on, { digest: core('core\tok', UNIT) })
  await boot($, w)
  const ui = await $.ui.mount({ ...WIDE, surface: 'desktop' })
  expect(await textsOf(ui)).toContain('Prop pal: flying, work is open')
  await ui.unmount()
})

test('a line in a form the panel does not know makes the lines unread', () => {
  const unread = { lines: null, unread: 'a line came in a form this panel does not know' }
  for (const row of ['core-line\tlater\tx', 'core-line\tunit\t', 'core-line\tunknown\tlater\tx', 'core-line\tunknown\twaiting']) {
    expect(parseDigest(core('core\tok', UNIT, row, QUESTION))?.core).toEqual(unread)
  }
  expect(parseDigest(core('core-line\tunit\tEarly', 'core\tok', 'core-line\tready\tr\tnot a ref', 'core-line\tunknown\tready\ts'))?.core).toEqual({
    lines: [
      { kind: 'ready', isUnknown: false, text: 'r', ref: null },
      { kind: 'ready', isUnknown: true, text: 's', ref: null },
    ],
    unread: null,
  })
  expect(parseDigest(digestText())?.core).toBeUndefined()
})

test('while readiness is not on record no pull request is said to wait for a sign-off', async ($, on) => {
  const w = world(on, { digest: core('core\tok', UNKNOWN.ready, ...reviews(mine(8, 'Fix the gadget'))) })
  await boot($, w)
  const texts = await pane($)
  expect(under(texts, 'Pull requests', 'Waiting on my review')).toEqual(['Unknown whether any needs you.'])
  expect(texts).toContain('Waiting on you unknown · UNKNOWN')
  expect(await band($)).not.toMatch(/needs you/)
  // A ready line the snapshot doubts says nothing of another pull request.
  w.set({ digest: core('core\tok', READY, ...reviews(mine(7, 'Add the widget', { ci: 'red' }), mine(8, 'Fix the gadget'))) })
  await w.clock.advance(10_000)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toContain('#8 Fix the gadget · waiting for your sign-off')
})

test('while the reading fails its last look at the pull requests says none of nothing', async ($, on) => {
  const NONE = /^(None of yours|Nothing waiting on your review)/
  const w = world(on, { digest: core('core\tok', ...reviews()) })
  await boot($, w)
  expect((await pane($)).filter(t => NONE.test(t)).length).toBe(2)
  w.set({ digest: '', digestExit: 1 })
  await w.clock.advance(10_000)
  expect((await pane($)).filter(t => NONE.test(t))).toEqual([])
})

test('a pull request is said to be listed only where one is', async ($, on) => {
  const w = world(on, { digest: core('core\tok', ...reviews().map(r => r.replace('waiting\t0', 'waiting\t2'))) })
  await boot($, w)
  const texts = await pane($)
  expect(under(texts, 'Waiting on my review', 'Recent decisions')).toEqual(['Some wait, none listed.'])
  expect(under(texts, 'Waiting on you', 'In flight')).toEqual(['A pull request needs you.'])
  expect(texts).toContain('Nothing is in progress. A pull request needs you.')
})

test("with no open pull request of the operator's, the pull requests card speaks only of theirs", async ($, on) => {
  const asked = reviews().map(r => r.replace('waiting\t0', 'waiting\t1')).concat('review-waiting\tacme/widgets\t7\tready\tdave\t5400\tAdd the widget')
  const w = world(on, { digest: core('core\tok', READY, ...asked) })
  await boot($, w)
  expect(under(await pane($), 'Pull requests', 'Waiting on my review')).toEqual(['None of yours is open.'])
})

test('a review list cut short says so, and proves nothing about what it leaves out', async ($, on) => {
  const asked = reviews().map(r => r.replace('waiting\t0', 'waiting\t3')).concat('review-waiting\tacme/widgets\t12\tready\tdave\t5400\tRework the docs')
  const w = world(on, { digest: core('core\tok', READY, ...asked) })
  await boot($, w)
  const texts = await pane($)
  expect(under(texts, 'Waiting on you', 'In flight')).toEqual([`Ready to merge: Add the widget (#7 in acme/widgets)${READ}`])
  expect(under(texts, 'Waiting on my review', 'Recent decisions')).toEqual(['#12 Rework the docs · from dave · 90m', 'and more'])
})

test('a long review request and a long decision go on indented too', async ($, on) => {
  const long = 'Move the docs to the new site before the release is out, and say so in the notes'
  const asked = reviews().map(r => r.replace('waiting\t0', 'waiting\t1')).concat(`review-waiting\tacme/widgets\t12\tready\tdave\t5400\t${long}`)
  const digest = digestText({ extra: ['core\tok', ...asked] }).replace(SHELL, '').replace(/^(decision\t[^\t]*\t[^\t]*\t).*$/gm, `$1${long}`)
  const w = world(on, { digest })
  await boot($, w)
  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 40 }, surface: 'terminal' })
  const texts = await textsOf(ui)
  await ui.unmount()
  for (const [title, next, head] of [
    ['Waiting on my review', 'Recent decisions', /^#12 /],
    ['Recent decisions', 'Limits and upkeep', /^[0-9]{4}-/],
  ] as const) {
    const rows = under(texts, title, next)
    expect(rows.filter(r => /^ {2}\S/.test(r)).length).toBeGreaterThan(1)
    expect(rows.filter(r => !head.test(r) && !/^ {2}\S/.test(r))).toEqual([])
  }
})

test('a list of reviews from an old look, or one kept from a failed reading, says so', async ($, on) => {
  const asked = reviews().map(r => r.replace('waiting\t0', 'waiting\t1')).concat('review-waiting\tacme/widgets\t12\tready\tdave\t5400\tRework the docs')
  const w = world(on, { digest: core('core\tok', ...asked) })
  await boot($, w)
  const title = async () => (await pane($)).filter(t => t.startsWith('Waiting on my review'))
  expect(await title()).toEqual(['Waiting on my review'])
  w.set({ digest: core('core\tok', ...asked.map(r => r.replace('ok\t120', 'ok\t900'))) })
  await w.clock.advance(10_000)
  expect(await title()).toEqual(['Waiting on my review · read 15m ago'])
  w.set({ digest: '', digestExit: 1 })
  await w.clock.advance(10_000)
  expect(await title()).toEqual(['Waiting on my review · of no known age'])
})

test('a look at the pull requests kept from a failed reading is not drawn as a fresh one', async ($, on) => {
  const w = world(on, { digest: core('core\tok', ...reviews().map(r => r.replace('ok\t120', 'ok\t900'))) })
  await boot($, w)
  const title = async () => (await pane($)).filter(t => t.startsWith('Pull requests'))
  expect(await title()).toEqual(['Pull requests · read 15m ago'])
  w.set({ digest: '', digestExit: 1 })
  await w.clock.advance(10_000)
  expect(await title()).toEqual(['Pull requests · of no known age'])
  w.set({ digest: core('core\tok', ...reviews()), digestExit: 0 })
  await w.clock.advance(10_000)
  expect(await title()).toEqual(['Pull requests'])
})
