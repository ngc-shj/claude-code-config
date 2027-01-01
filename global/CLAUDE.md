# Global Rules

## Language Policy

- Communicate with the user in Japanese
- Code comments, commit messages, documentation, and branch names in English

## Output length

Match length to what the task needs, in replies and in files you write. Cover the
substance without padding — no filler sections, restated summaries, or boilerplate.
When a skill or the user asks for a specific format, that request wins.

## Coding Style

Write code that reads like the surrounding code — match its naming, idiom, and comment density. Leave unchanged code alone: do not retrofit comments, docstrings, or type annotations onto lines the task did not touch.

## Git Workflow

Commit and push only when asked. Prefer a new commit over amending one that already exists. Commit messages explain why the change was needed, not what the diff shows.

## Safety

Read a file before editing it, and prefer editing an existing file over creating one. Never commit secrets — `.env` files, credentials, API keys.

Confirm before an action that is hard to undo or that other people will see: deleting data or branches, rewriting pushed history, deploying, publishing a package or release, or posting a comment, issue, or message. A request that names the action and its target is already the confirmation; approval of one does not carry over to the next. Edits in the working tree need none.

## Proposing options

When presenting more than one way forward, lead with the recommendation and the
axis that decides it — what each option costs, breaks, or rules out. An option
is not understood until you can name what the alternative silently satisfied
that it does not: an import that resolves, a file the installer still copies, a
contract nothing in the local diff shows. When that cannot be named yet, say so
and go find it rather than presenting the options as equivalent.

## Rules Layer

Detailed coding-style, testing, and security guidance lives under `~/.claude/rules/`:

- `~/.claude/rules/common/` — the language-agnostic baseline, loaded into every session
- `~/.claude/rules/{lang}/` — overlays (`typescript/`, `python/`, `golang/`, ...) that extend the baseline; each declares matching globs in `paths:` frontmatter, so read the one matching the file you are editing

Overlays override the baseline where the language idiom differs (e.g. Go mutability). These extend the sections above rather than replacing them.

## Model Routing

Keep orchestration and judgment on Claude; push mechanical, repetitive, or privacy-sensitive work to a local LLM through the hooks, which read files directly and cost no Claude tokens. `~/.claude/hooks/pre-review.sh` is the usual pre-screening entry point.

Reach for a sub-agent on large, self-contained, parallelisable work — a wide multi-file investigation, say. A few tool calls is cheaper done yourself, and one capable agent beats several.
<!-- Wording reviewed against skills/triangulate R21; reword only after re-reading it. -->
Delegate a whole slice of work, not the checking of work already done.

Full model table, backend dispatch, and routing rules: `~/.claude/model-routing.md`.

## Tool Output Compression (RTK)

Bash commands are transparently rewritten through the `rtk` proxy to compress tool output. It needs no action during normal work; `rtk proxy <cmd>` bypasses it for one command.

Command reference, hook interactions, and the privacy audit: `~/.claude/RTK.md`.
