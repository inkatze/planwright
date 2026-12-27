import type { PanelCore, PanelCoreLine, PanelDigest } from '../../types'

// What the panel says where the core writes its status lines
// (docs/core-rewrite/panel-lines.md): the core's lines as they came, and
// around them words that count nothing.

type Kind = PanelCoreLine['kind']

const rowsOf = (c: PanelCore, ...kinds: Kind[]): PanelCoreLine[] => (c.lines ?? []).filter(l => kinds.includes(l.kind))

export const coreHas = (c: PanelCore, kind: Kind): boolean => rowsOf(c, kind).some(l => !l.isUnknown)

// The core's records of these kinds are not whole, so no line is not none.
export const coreLacks = (c: PanelCore, ...kinds: Kind[]): boolean => c.unread !== null || rowsOf(c, ...kinds).some(l => l.isUnknown)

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

// What the reviews snapshot says of the pull requests the core has no line
// for: one needs the operator, none does, or it cannot tell.
export type Pulls = 'needed' | 'none' | 'unknown'

export function coreSummary(c: PanelCore, pulls: Pulls): string {
  if (c.unread !== null) {
    return `What is going on is unknown: ${c.unread}.${c.lines?.length ? ' The lines below are from the last read.' : ''}`
  }
  const asks = [
    ...(coreHas(c, 'waiting') ? ['something waits for your answer'] : []),
    ...(coreHas(c, 'ready') ? ['a pull request is ready for you to merge'] : []),
    ...(pulls === 'needed' ? ['a pull request listed below needs you'] : []),
  ].join(', and ')
  const work = coreHas(c, 'unit') ? 'Open work is listed below.' : coreLacks(c, 'unit') ? 'Whether work is in progress is not fully known.' : 'Nothing is in progress.'
  const said = asks === '' ? '' : ` ${asks[0]!.toUpperCase()}${asks.slice(1)}.`
  if (coreLacks(c, 'waiting', 'ready') || pulls === 'unknown') return `${work}${said} Whether anything ${asks === '' ? '' : 'else '}needs you is not known.`
  return `${work}${said || ' Nothing needs you right now.'}`
}

const NO_LINE: Record<Pulls, string> = {
  needed: 'A pull request listed below needs you.',
  none: 'Nothing waits on you.',
  unknown: 'Unknown whether a pull request needs you.',
}

export function coreWaitingRows(c: PanelCore, pulls: Pulls): string[] {
  const rows = rowsOf(c, 'waiting', 'ready').map(l => l.text)
  if (c.unread !== null) return [...rows, `Unknown whether anything ${rows.length > 0 ? 'else ' : ''}waits on you.`]
  return rows.length > 0 ? rows : [NO_LINE[pulls]]
}

export function coreUnitRows(c: PanelCore): string[] {
  const rows = rowsOf(c, 'unit').map(l => l.text)
  if (c.unread !== null) return [...rows, `Unknown what ${rows.length > 0 ? 'else ' : ''}is in progress.`]
  return rows
}
