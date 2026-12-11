# <Task title>

**Goal:** <one sentence>
**Reviewer:** <model chosen in Phase 0>
**Brainstorm:** <yes | no>

## Original request
<the user's request, verbatim, plus later clarifications; reviewers check against this>

## Approach
- Chosen: <approach> — <why>
- Rejected: <alternative> — <one-line reason>
<without a brainstorm: one line with the approach, then "no brainstorm">

## Scope
- In: <...>
- Out: <... explicitly not doing>

## Context
<2–5 lines: relevant existing code, patterns to follow, constraints (versions, APIs, conventions)>

## Phases

### - [ ] Phase 1: <deliverable>
**Files:**
- Create: `path/to/new.ts` — <responsibility>
- Modify: `path/to/existing.ts` — <what changes>
- Test: `path/to/existing.test.ts`

**Interfaces:** produces `<exact names/signatures later phases use>`

**Steps:**
1. <concrete action>
2. <concrete action>

**Verify:** `<exact command>` → <expected result>

### - [ ] Phase 2: <deliverable>
...

## Edge cases & risks
- <case> → <how handled / which phase>

## Verification (final)
- `<lint command>`
- `<typecheck command>`
- `<test command>`

## Audit log
<filled after Phase 2: accepted / rejected items with one-line reasons>

## Deviations
<filled during execution: what changed vs plan and why>
