# About this fork

This repository is a fork of [`kunchenguid/firstmate`](https://github.com/kunchenguid/firstmate).
This document records what this fork carries over upstream, which add-ons attach to it, and how changes move between the two.
It holds mechanism only and contains no site-specific or private data.

## Policy

Every change goes to the first of these that fits:

1. **Upstream first.**
   Generic firstmate behavior is proposed to upstream as a small, opt-in pull request.
   Before building anything, check whether upstream already has it or is building it, so the fork does not duplicate work upstream will land.
2. **Add-ons second.**
   Personal or site-specific behavior, and anything reachable from an existing extension point, lives in its own repository and attaches to firstmate without editing it.
3. **A thin fork last.**
   The fork carries only what upstream has declined or has not merged yet and that cannot be an add-on.
   Each carried change is recorded in the ledger below with the condition that retires it.

The aim is a fork that stays close to upstream, syncs cheaply, and shrinks as upstream absorbs its changes.

## Carry ledger

One row per change the fork carries over upstream.
Remove a row when its drop condition is met, and note the removal in the sync merge message.

| Change | Files | Why it is carried | Upstream | Drop when |
| --- | --- | --- | --- | --- |
| Paseo agent runtime backend `paseo-agent` (opt-in, explicit-only) | `bin/backends/paseo-agent.sh`, its row in the capability table and its dispatch arms in `bin/fm-backend.sh`, `bin/fm-spawn.sh`, `bin/fm-control.sh`, `bin/fm-control-lib.sh`, `bin/fm-teardown.sh`, and `bin/fm-busy-lib.sh`, `docs/paseo-agent-backend.md`, `tests/fm-backend-paseo-agent.test.sh`, `tests/fm-spawn-paseo-agent-env.test.sh` | The runtime backend list is hard-coded in core, so a backend cannot be an add-on. Upstream merged a different design under the name `paseo` (macOS terminal tabs in a shared workspace, Treehouse worktrees), while this carry runs each worker as a headless Paseo agent in a Paseo-owned worktree, so the carry was renamed to `paseo-agent` to keep both. | Upstream `paseo` merged as [#4728](https://github.com/kunchenguid/firstmate/pull/4728); the agent design is closest to open upstream pull request [#2187](https://github.com/kunchenguid/firstmate/pull/2187) | Upstream merges a Paseo agent backend, or `paseo-agent` is no longer used; then keep only the pieces upstream lacks and propose those, or drop them. |
| Paseo project registration helper | `bin/fm-paseo-project.sh`, `tests/fm-paseo-project.test.sh`, Paseo registration sections in [the `project-management` skill](.agents/skills/project-management/SKILL.md#automatic-paseo-registration) | Registers a firstmate project in Paseo so the backend can match its checkout; depends on the carried `paseo-agent` backend and runs only when it is selected. | None | The `paseo-agent` row is dropped, or upstream's backend covers project registration. |
| Worker GitHub identities and bot inbox intake | `bin/fm-gh-identity.sh`, `bin/fm-gh-api-lib.sh`, `bin/fm-gh-bot-check.sh`, identity hooks in `bin/fm-spawn.sh` and `bin/fm-teardown.sh`, [`docs/configuration.md`](docs/configuration.md#github-identities-configgithub-identity-configgithub-bot), `tests/fm-gh-identity.test.sh`, `tests/fm-gh-bot-check.test.sh` | Lets workers open pull requests under a configured bot identity and lets the home take work from a bot inbox; it changes spawn and teardown, so it cannot be an add-on. | None | Upstream ships worker identities, or the fork stops using a bot identity. |
| GitHub bot assignment intake, replies, and merges | `bin/fm-gh-bot-check.sh`, bot paths in `bin/fm-pr-merge.sh` and `bin/fm-pr-check.sh`, the bot-assignment line in `bin/fm-dod-lib.sh`, `tests/fm-pr-merge.test.sh`, `tests/fm-pr-check-security.test.sh` | Subscribes the configured bot to each worker pull request and merges as the bot; it lives in the merge path and the generated brief. | None | Upstream ships bot assignment and bot merges, or the fork drops the bot. |
| AgentMail inbox intake, replies, and daily emails | `bin/fm-agentmail-check.sh`, `bin/fm-agentmail-lib.sh`, `bin/fm-agentmail-send.sh`, `bin/fm-agentmail-daily.sh`, [`docs/configuration.md`](docs/configuration.md#agentmail-inbox-configagentmail-configagentmailkey), `tests/fm-agentmail.test.sh` | Gives the home its own email inbox as an intake and reply channel. | None | Upstream ships an email channel, or this moves to an external process-event adapter. |
| Worker pull request body shape and privacy rules | `fm_pr_shape_block` in `bin/fm-dod-lib.sh`, `tests/fm-dod-lib.test.sh` | Every generated brief tells the worker one pull request body shape and keeps the owner's words out of public pull requests; brief generation has no extension point. | None | Upstream adopts a pull request body contract, or `config/brief-include.md` can carry it. |
| Captain attention feed | `bin/fm-attention.sh`, `bin/fm-fleet-ledger.sh`, ledger events in `bin/fm-captain-hold.sh`, `opened_epoch` in `bin/fm-fleet-snapshot.sh` and `status_open_decisions_at` in `bin/fm-classify-lib.sh`, [`docs/fleet-ledger.md`](docs/fleet-ledger.md), `tests/fm-attention.test.sh`, `tests/fm-captain-hold-lifecycle.test.sh` | A deterministic feed of what waits on the captain, with session activity and in-flight tasks; it writes events from inside the captain-hold path. | None | Upstream ships an equivalent feed, or the feed's consumers move to read-only snapshots. |
| Worker output conventions and advisory prose lint | [`.agents/skills/output-conventions/`](.agents/skills/output-conventions/SKILL.md), `bin/fm-prose-lint.sh`, the output-conventions section in `bin/fm-brief.sh`, `tests/fm-prose-lint.test.sh`, `tests/fm-brief.test.sh` | Every worker brief points at one plain-language writing profile and a warn-only lint. | None | Upstream ships worker writing conventions, or `config/brief-include.md` can carry them. |
| Gate decision helper and its A/B experiment | `bin/fm-gate-decide.sh`, `bin/fm-gate-ab.sh`, the gate section of [`validation-supervision`](.agents/skills/validation-supervision/SKILL.md), `tests/fm-gate-decide.test.sh`, `tests/fm-gate-ab.test.sh` | Sends parked validation-gate decisions to a worker as one steer and measures that against the manual path. | None | Upstream ships a gate decision helper, or the experiment ends without adoption. |
| Wake-noise suppression | `bin/fm-wake-suppress-lib.sh`, its calls in `bin/fm-watch.sh`, `bin/fm-supervision-host.sh`, `bin/fm-branch-outcome.sh`, `bin/fm-branch-report.sh`, `bin/fm-claude-stop-autoarm.sh`, and `bin/fm-wake-drain.sh`, the stored-row delivery receipt in `.pi/extensions/fm-branch-supervision.ts`, [`docs/configuration.md`](docs/configuration.md#wake-noise-suppression-configwake-noise-suppression), `tests/fm-wake-noise-suppression.test.sh` | Keeps repeat captain outcomes and empty recovery wakes away from the main session, opt-in through `config/wake-noise-suppression`; it changes wake triage, which has no extension point. | None | Upstream ships equivalent suppression. |
| cd-guard next-step reasons and absolute wake-drain recipes | `bin/fm-cd-command-policy.mjs`, `bin/fm-cd-pretool-check.sh`, the acknowledgement recipe in `bin/fm-wake-drain.sh`, [`docs/cd-guard.md`](docs/cd-guard.md), `tests/fm-cd-pretool-check.test.sh` | A refused `cd` names the concrete next step, and the drain prints recipes that work from any directory. | None | Upstream words its refusals and recipes the same way. |
| Explicit-home retry hints and handled-steer archive | `bin/fm-home-hint-lib.sh`, its call in `bin/fm-send.sh`, `archive_handled_steers` in `bin/fm-teardown.sh`, `tests/fm-send-strict.test.sh`, `tests/fm-teardown-endpoint-safety.test.sh` | A refusal for a missing `FM_HOME` prints the retry command, and cleanup keeps handled steering messages under `data/<id>/steers/`. | None | Upstream ships both. |
| Documentation check skips validation scratch | The `.validation-tmp` exclusion in `bin/fm-doc-audience-check.sh` | The documentation check must not inventory the validation pipeline's scratch copies. | None | Upstream excludes them. |
| Fork pointers in contributor docs | The fork notes in `CONTRIBUTING.md` and the Add-on index here | Sends fork contributors to this file instead of upstream's workflow. | Not proposed: fork-only. | The fork is retired. |

Carry a change that is pending upstream as the exact upstream pull request commit, not a rewritten variant.
Preserving commit identity helps Git recognize shared history when upstream merges it; squash or rebase merges and overlapping changes can still require conflict resolution.

## Add-on index

Each add-on is its own repository, installed and upgraded separately from any firstmate home.
No add-on edits this repository.

| Add-on | What it does | How it attaches | Install |
| --- | --- | --- | --- |
| [Quarterdeck](https://github.com/ryannmicua/quarterdeck) | Renders one local review page from homes' backlogs, reports, and `bin/fm-bearings-snapshot.sh --json`. | Standalone consumer of durable records and machine outputs; serving is read-only by default, with optional report review marks. | See its README Quick Start. |
| [firstmate-claude-artifacts](https://github.com/ryannmicua/firstmate-claude-artifacts) | Lets Claude artifacts and Claude Docs serve as a review surface: a comment-check adapter plus a watcher skill for workers. | Trusted external process-event adapter bound through `bin/fm-extension.sh` into `config/extensions.d/` ([`docs/extension-bindings.md`](docs/extension-bindings.md)), plus a user-level skill outside the repository. | See its README and tutorial. |
| [fm-recall](https://github.com/ryannmicua/fm-recall) | Planned history search: a local, owner-only SQLite FTS5 index of a home's backlog, reports, briefs, status, archived steers, and no-mistakes findings plus Claude Code, Codex, and OpenCode transcripts, answering with bounded excerpts and source pointers. | Read-only consumer of the home's records and the harness transcript directories that changes nothing in the home, plus a planned agent skill outside the repository. | Not installable yet: repository created (private), not implemented. |

Extension points that exist today, in order of preference for new add-ons:

- A read-only consumer of `data/`, `state/`, and machine outputs such as `bin/fm-bearings-snapshot.sh --json`.
- A trusted external process-event adapter bound under `config/extensions.d/`; [`docs/extension-bindings.md`](docs/extension-bindings.md) owns the contract and states what it does not cover.
- Home brief additions through `config/brief-include.md` ([`docs/configuration.md`](docs/configuration.md#home-brief-include-configbrief-includemd) owns scope and constraints).
- User-level skills and harness settings, which live outside the repository.

There is no executable out-of-tree hook into wake triage, brief generation, runtime backend dispatch, or the validation pipeline.
A change that needs one is an upstream proposal, or a ledger row here while it is pending.

## Syncing from upstream

Sync by merge, not rebase, about weekly or whenever an upstream fix is wanted.
Rebasing would rewrite the published default branch that homes fast-forward to.

1. Keep a remote named `kunchenguid` for the original project on the checkout: `git remote add kunchenguid https://github.com/kunchenguid/firstmate`, then `git fetch kunchenguid`.
   Do not name it `upstream`: firstmate's publication gate (`bin/fm-role-lib.sh`) takes a task's publication target from the first remote named `upstream`, `github`, or `origin`, so an `upstream` remote would point every fork task at the original project.
2. As an ordinary ship task, branch from the fork's default branch and run `git merge kunchenguid/main`.
3. Resolve conflicts, preferring upstream's version of shared files and re-applying carried changes on top.
4. Drop any carried patch that upstream now duplicates, remove its ledger row, and name it in the merge message.
5. Validate through the normal delivery path for this repository.
6. Open the pull request against the fork, never against upstream, and confirm the base repository before pushing; the captain merges.
7. After the merge, update running homes by fast-forward with `/updatefirstmate`.

## Proposing a change upstream

Upstream's `CONTRIBUTING.md` owns the contribution rules; this is how the fork applies them.

Each home that ships fork changes declares `maintainer github.com/ryannmicua/firstmate` in its `config/firstmate-role`, written by hand ([`docs/configuration.md`](docs/configuration.md#firstmate-role-configfirstmate-role) owns the schema).
That standing grant covers only the fork; a contribution to the original project needs its own per-task consent.

1. Search first: `git fetch kunchenguid`, then search upstream's log and pull requests for the topic; contribute to an existing thread instead of building a parallel version.
2. Use a separate checkout whose `origin` is upstream, initialized for the validation pipeline with the fork as the push fork, as upstream's `CONTRIBUTING.md` describes.
3. Branch from `kunchenguid/main`, never from the fork's default branch, so the pull request carries only its own change.
4. Keep it to one concern per pull request, opt-in behind a `config/` presence file where behavior changes, with no growth of `AGENTS.md` beyond a pointer.
5. Include tests and live evidence, and answer upstream review within its stale window.
6. Each upstream pull request is public and outward-facing, so it needs the captain's go-ahead individually, recorded on that task as `--upstream-consent github.com/kunchenguid/firstmate`.
7. Pin the default GitHub repository for fork checkouts to the fork, and name the repository explicitly in fork-targeted pull request commands, so a fork pull request is never opened upstream by mistake.
