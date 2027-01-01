# Phase 16 — Static route hardening + docs reconciliation : Context

date: 2027-01-01
source: PR #30 read-only audit (PO autonomy grant 2027-01-01)
audience: PM and future implementation planner/child

## Confirmed findings

### F8 — Static-serving hardening (accepted, needs clean re-implementation)

PR #30 changes `lib/citri/dashboard/rack_support.rb`: extensionless paths
resolve to `#{decoded}.html`, rescuing `ArgumentError` for decoded null bytes
before the `contained_in_build_root?` containment check. The change is
accepted by the audit; it currently exists only inside the unmerged 107-file
PR #30 branch. It must be re-implemented cleanly with its own tests.

### Six reproduced doc conflicts (PR #30 vs main)

`git merge-tree` reproduction (exit 1, tree `ddb80bbd...`) shows add/add
conflicts in: `CONTRIBUTING.md`, `docs/ARCHITECTURE.md`,
`docs/CONFIGURATION.md`, `docs/DEVELOPMENT.md`, `docs/GETTING-STARTED.md`,
`docs/TESTING.md`. Evidence: `/tmp/pr30-merge-tree-check.txt`. PR #30 stays
unmerged (PO gate); the docs must be reconciled independently of it.

PO doctrine constraint: public documentation must not mention Gitea or private
infrastructure — redirect to GitHub (`brocasm/citri-server`) where applicable.

## Scope (locked)

- R-68: static route hardening re-implemented with tests — extensionless
  resolution to `.html`, null-byte `ArgumentError` rescue, containment check
  preserved, no path traversal.
- R-69: docs reconciliation — resolve the six conflicting docs independently of
  PR #30, honoring the public-docs doctrine (no Gitea/private infra mentions).

## Non-goals

- No PR #30 merge or reconciliation of its 107-file scope (PO gate).
- No auto-update work (issue #27 is PO-gated separately).
- No deploy, live verification, push, PR, merge, tag, release.

## Files (expected)

- `lib/citri/dashboard/rack_support.rb`
- `test/` static-serving tests (new or extended)
- `CONTRIBUTING.md`, `docs/ARCHITECTURE.md`, `docs/CONFIGURATION.md`,
  `docs/DEVELOPMENT.md`, `docs/GETTING-STARTED.md`, `docs/TESTING.md`

## Verification

Ruby via Docker `ruby:3.3` only; dependency-install failure is a blocker.
Docs checks are review-based (doctrine grep for Gitea/private infra mentions).
