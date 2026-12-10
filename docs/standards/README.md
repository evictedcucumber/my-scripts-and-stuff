# Script standards

Standards that apply to every script in this repository. [CLAUDE.md](../../CLAUDE.md)
describes the repo layout and how to work in it; [README.md](../../README.md)
documents how to run each script; these documents define **what a script must look
like**.

Enforcement today: `shellcheck`, PSScriptAnalyzer (pinned at 1.25.0) and the
sandbox `.wsb` check run at pre-commit and in CI; everything else is held by review. Open items are
in [adoption.md](adoption.md).

- [general.md](general.md): every script, any language.
- [bash.md](bash.md): every `*.sh` file, in addition to `general.md`.
- [powershell.md](powershell.md): every `*.ps1` file, in addition to `general.md`.
- [adoption.md](adoption.md): what is enforced today and the open items.

## How to read the rules

- **Keywords.** MUST / MUST NOT are requirements with no exceptions unless a rule
  says so. SHOULD / SHOULD NOT are the default; deviate only with a reason. MAY is
  optional.
- **IDs.** Every rule has a stable ID (`GEN-30`, `SH-01`, `PS-04`). IDs are never
  renumbered or reused; a removed rule leaves a gap. Reference them in commit
  messages, reviews, and exception comments.
- **Examples.** Where a rule cites a script, that script shows the pattern.

## Exceptions

A script may deviate from a rule only when the deviation is deliberate and visible:

- If a linter flags it, use the linter's own suppression mechanism, scoped to the
  smallest possible region, with the reason next to it (see `SH-50`, `PS-60`).
- Otherwise, put a comment on or directly above the deviating code:
  `# standards-exception: SH-17 <reason>` (Bash) or
  `# standards-exception: PS-14 <reason>` (PowerShell). The prefix is greppable so
  exceptions can be audited.
- If the same exception keeps recurring, the rule is wrong; change the rule.

## Changing the standards

Edit the relevant document and keep IDs stable: add new rules at the end of their
section with the next unused number. Keep [adoption.md](adoption.md) accurate.
