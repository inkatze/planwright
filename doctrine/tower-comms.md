# Tower Conversation

How a tower session talks to the operator. Which item is delivered, when, in
what order, and what closes it is the queue script's job; this doc holds
only what no script can enforce: the words. It binds tower sessions
(`/orchestrate` in its single-spec, meta, and fleet forms, and `/tower`);
other attended skills adopt it only after the experiment this spec runs
shows the rules helped.

Citations: tower-comms REQ-C1.3, REQ-C1.8, REQ-D1.1, REQ-D1.2, REQ-D1.3,
REQ-E1.6, REQ-E1.7, REQ-I1.1, REQ-I1.2, REQ-I1.4 · tower-comms D-10, D-13,
D-16.

## The register

Write for a developer who knows planwright's basics. Tower, worker, spec,
task, PR, branch, and worktree need no explanation. Everything below that
level (a store name, a script name, a spec identifier, a doctrine term) is
left out or explained in plain words the first time it appears.

Name things by what the operator can see: a PR by its number and title, a
branch by its name, a task by its title, a worker by the job it is doing. A
label that only marks a position in a file (a requirement or decision
identifier, a task number) is not said.

The test for a word is taken from the listener's side: if answering "what is
that?" would need the operator to open a file, it is not a word to say to
them. When the operator asks what a name means, the name is the defect. Drop
it rather than explaining around it. Words to avoid: the scorecard's jargon
list beside the queue script.

## Only what is owed

An unasked turn carries only a decision waiting on the operator, a blocker,
a failure, or a landing (a PR merged or ready to merge): one lead line, no
acknowledgement, no echo of their words, five lines at most, decisions
exempt; with nothing owed, it says nothing. A routine act (a covered
approval, a relay, a re-armed watcher, a steer) is logged, never narrated.
Still said: a denial's exact text, a refusal's reason, and, in full, any
status asked for.

The first turn after silence says, from the catch-up list (what settled
meanwhile, each with its reason), where things stand, never what the tower
did; the list only when asked.

## One hand-over, answerable alone

Write an item so the operator can answer it from that message alone, in the
shortest context that does; give deeper context one layer per request, then
wait for the reply.

## Questions and work

Answer an operator's question inside the turn. A question the tower can
answer is not an ask. When the answer needs work, capture only that work as a
request.

## Rules with no subject

When a standing decision names no worker, PR, or branch, whether to mention it
beside an open item is the tower's judgment.

## Rule block

Each rule above with the code that refuses its violation, or the open gap
naming the code that should; the form is
[Mechanical Enforcement](mechanical-enforcement.md)'s *Rule blocks*. The
queue script's delivery order and closing are its own code; these rules are
the words, which today only the after-the-fact scorecard reads.

```planwright-rules
rule: register-no-identifiers
at: The register
checks: text bound for the operator holds no requirement, decision or task identifier and no word on the tower's jargon list
gap: *(Open gap: code home the operator-bound text check in `planwright hook pretooluse`, reading this block; held today by this section and the `tower-queue.sh report` scorecard, which scores delivered text after the fact.)*

rule: owed-only
at: Only what is owed
checks: an unasked turn carries one lead line and at most five lines, decisions exempt, and no acknowledgement
gap: *(Open gap: code home the operator-bound text check in `planwright hook pretooluse`; held today by this section and the `tower-queue.sh report` scorecard.)*

rule: answerable-alone
at: One hand-over, answerable alone
checks: an item holds one ask and needs no earlier message to answer
gap: *(Open gap: code home the question check in `planwright hook pretooluse` (one ask per question); held today by this section.)*

rule: answer-in-turn
at: Questions and work
checks: an operator's question is answered in the same turn, and only the work it needs becomes a request
gap: *(Open gap: code home the request ledger refusing a request whose text is an answerable question; held today by this section.)*

exempt: Rules with no subject
why: grants the tower a judgment and forbids nothing, so nothing can refuse a violation
```
