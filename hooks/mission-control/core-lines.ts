import type { PanelCore, PanelCoreLine, PanelDigest, PanelReviews } from '../../types'

// What the panel says where the core writes its status lines
// (docs/core-rewrite/panel-lines.md): the core's lines as they came, and
// around them words that count nothing.

type Kind = PanelCoreLine['kind']

const rowsOf = (c: PanelCore, ...kinds: Kind[]): PanelCoreLine[] => (c.lines ?? []).filter(l => kinds.includes(l.kind))

export const coreHas = (c: PanelCore, kind: Kind): boolean => rowsOf(c, kind).some(l => !l.isUnknown)

// The core's records of these kinds are not whole, so no line is not none.
export const coreLacks = (c: PanelCore, ...kinds: Kind[]): boolean => c.unread !== null || rowsOf(c, ...kinds).some(l => l.isUnknown)

// Whether a pull request the core does not name ready is known not to be. A
// line the reviews snapshot doubts is of the one pull request it names.
export const isReadinessWhole = (c: PanelCore): boolean => c.unread === null && !rowsOf(c, 'ready').some(l => l.isUnknown && l.ref === null)

// GitHub reads an owner and a repository in any letter case.
const isRef = (ref: string | null, repo: string, n: number): boolean => ref?.toLowerCase() === `${repo}#${n}`.toLowerCase()

export const isReadyInCore = (c: PanelCore, repo: string, n: number): boolean =>
  rowsOf(c, 'ready').some(l => !l.isUnknown && isRef(l.ref, repo, n))

const READY = /^Ready to merge: /

// The core's lines beside the reviews snapshot: a pull request the snapshot
// shows as a draft, without a green check or a review of its head, with open
// threads, or no longer open is not known to be ready; nor is a line that names
// none.
export function coreOf(d: PanelDigest | null | undefined): PanelCore | undefined {
  const c = d?.core
  const r = d?.reviews
  if (!c?.lines || !r?.isAvailable) return c
  const isWhole = r.mineTotal === r.mine.length && r.waitingTotal === r.waiting.length
  const isDoubted = (ref: string | null): boolean => {
    if (ref === null) return true
    const at = (p: { repo: string; number: number }) => isRef(ref, p.repo, p.number)
    const mine = r.mine.filter(at)
    const others = r.waiting.filter(at)
    if (mine.length + others.length === 0) return isWhole
    return mine.some(p => p.isDraft || p.ci !== 'green' || !p.isHeadReviewed || p.unresolved > 0) || others.some(p => p.isDraft)
  }
  return {
    ...c,
    lines: c.lines.map(l =>
      l.kind === 'ready' && !l.isUnknown && isDoubted(l.ref)
        ? { ...l, isUnknown: true, text: `Whether this is ready to merge is not known, the last look at the pull requests does not show it: ${l.text.replace(READY, '')}` }
        : l,
    ),
  }
}

// The age a snapshot is old at.
export const STALE_READ_S = 600
export const isFresh = (r: PanelReviews): boolean => r.age !== null && r.age < STALE_READ_S

// What the reviews snapshot says of the pull requests the core has no line
// for: whether one it lists needs the operator, and whether it would show any
// other that does. Only a fresh one that lists all it counted would.
export type Pulls = { isNeeded: boolean; isKnown: boolean }

export function coreSummary(c: PanelCore, pulls: Pulls): string {
  if (c.unread !== null) {
    return `What is going on is unknown: ${c.unread}.${c.lines?.length ? ' The lines below are from the last read.' : ''}`
  }
  const asks = [
    ...(coreHas(c, 'waiting') ? ['something waits for your answer'] : []),
    ...(coreHas(c, 'ready') ? ['a pull request is ready for you to merge'] : []),
    ...(pulls.isNeeded ? ['a pull request listed below needs you'] : []),
  ].join(', and ')
  const work = coreHas(c, 'unit') ? 'Open work is listed below.' : coreLacks(c, 'unit') ? 'Whether work is in progress is not fully known.' : 'Nothing is in progress.'
  const said = asks === '' ? '' : ` ${asks[0]!.toUpperCase()}${asks.slice(1)}.`
  if (coreLacks(c, 'waiting', 'ready') || !pulls.isKnown) return `${work}${said} Whether anything ${asks === '' ? '' : 'else '}needs you is not known.`
  return `${work}${said || ' Nothing needs you right now.'}`
}

export function coreWaitingRows(c: PanelCore, pulls: Pulls): string[] {
  const rows = rowsOf(c, 'waiting', 'ready').map(l => l.text)
  if (c.unread !== null) return [...rows, `Unknown whether anything ${rows.length > 0 ? 'else ' : ''}waits on you.`]
  if (rows.length > 0) return rows
  if (pulls.isNeeded) return ['A pull request listed below needs you.', ...(pulls.isKnown ? [] : ['Unknown whether another does.'])]
  return [pulls.isKnown ? 'Nothing waits on you.' : 'Unknown whether a pull request needs you.']
}

const UNITS_SHOWN = 20

export function coreUnitRows(c: PanelCore): string[] {
  const all = rowsOf(c, 'unit')
  let n = 0
  const shown = all.filter(l => l.isUnknown || ++n <= UNITS_SHOWN)
  const rows = shown.map(l => l.text)
  if (shown.length < all.length) rows.push('and more, not listed here')
  if (c.unread !== null) return [...rows, `Unknown what ${rows.length > 0 ? 'else ' : ''}is in progress.`]
  return rows
}
