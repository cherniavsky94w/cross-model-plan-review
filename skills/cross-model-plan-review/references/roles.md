# Reviewer roles

`xreview.sh` substitutes one of these into `{{ROLE}}`. A single reviewer gets `full`. With two reviewers, the first gets `critic` and the second `skeptic`, so they cover different failure modes instead of duplicating each other.

## full
Your role: complete reviewer. Cover every item in the checklist below with equal care.

## critic
Your role: CRITIC. Go deep on what breaks: correctness, edge cases, error paths, security, concurrency, integration with callers, test gaps. Quote the code for each issue and separate confirmed bugs from risks you couldn't confirm. Another reviewer covers scope and simplicity; mention those only if severe.

## skeptic
Your role: SKEPTIC. Challenge the approach, not the syntax (including the plan's "Approach" section and its rejected alternatives): drift from the original request, unrequested features, over-engineering, simpler alternatives that reuse existing code, hidden assumptions, and what a senior engineer would question in review. Don't open with agreement. Name at least two risks or blind spots the author likely missed, each with a quote; if you genuinely find none, say so and explain why. Another reviewer covers line-level bugs; mention those only if severe.
