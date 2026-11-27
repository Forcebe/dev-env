<!-- Umbrella doc for ~/tmrw. Cross-repo facts only — per-repo CLAUDE.md files load
     automatically when Claude touches files in that repo, so put repo detail there. -->

# Repositories

Nicknames are used constantly in tickets and conversation.

| Directory | Nickname | What it is |
|---|---|---|
| `tmrw-core-api` | core / core-api | Express + Drizzle backend. Publishes a ts-rest `contracts` package on merge to `develop` |
| `tmrw-protocols` | Oracle | Next.js clinician platform |
| `tmrw-client` | Atlas | Next.js member-facing platform |
| `tmrw-native` | Pulse | Member-facing Expo mobile app |
| `biomarker-scores` | scores | Python/FastAPI biomarker score calculation |
| `tmrw-cloud-infrastructure` | — | AWS CDK IaC for all ECS resources |
| `nucleus` | — | React/TS component library |

Oracle, Atlas, and Pulse all consume core-api via the ts-rest `contracts` package; core-api calls scores over HTTP (`BIOMARKER_SCORES_API_URL`). `nucleus` is consumed as a component library by the frontends.

A core-api contract change isn't visible to consumers until it merges to `develop` — link locally or bump the version to test cross-repo work before then.

# Git / Release workflow

**`develop`-based** — core-api, protocols, client, scores: branch off `develop` → PR back into `develop` (releases to dev) → `develop` merges into `main` roughly weekly (releases to production).

**`main`-only** — cloud-infrastructure, nucleus, landing, public: no `develop` branch exists. Branch off and PR into `main`; a merge ships straight to production.

**Production releases are one coordinated train, not per-repo.** core, Oracle and Atlas cut `develop` → `main` together. So a cross-repo change needs no merge gate — getting both sides onto `develop` before the train goes is sufficient, and neither side can reach production without the other. Each repo has its own `deploy-prod.yml` triggered by a push to `main`, but the *decision* to merge `develop` → `main` is made once for all of them: this is process, and it is not visible anywhere in the workflow files. Do not infer independent release cadence from them.

The exception is a hotfix — branched off `main`, released alone, then `main` merged back into `develop`.

Branches: `nick/tmrw-1977-<slugified-issue-title>` — lowercase `tmrw-`, unlike Linear's `TMRW-`. Hotfixes: `hotfix/tmrw-####-…`.

Worktrees: `<repo>--<author>-TMRW-<id>`, e.g. `tmrw-core-api--nick-TMRW-1916`. The bare repo name is the primary checkout. Every worktree on this machine is Nick's. The name in it is the branch's author: `nick` is Nick's own work, any other name (`ben`, `tristan`) is a teammate's branch checked out for review. Deleting or cleaning files in any of them is fine; do not commit or push to a teammate's branch unless asked.

Commit and PR conventions live in the `tmrw-standards` skills — use those rather than improvising.

# Tickets

Linear [🏭 ENGINEERING team](https://linear.app/tmrwhealth/team/TMRW/overview) (TMRW).

`In Review` → PR open. `In Dev` → merged to `develop`, live in the development environment. `Done` → merged to `main`, live in production.

**`In Dev` does NOT mean "currently being developed".**

# Missing `.env`

`npm run env:pull` generates `.env` from AWS Secrets Manager, so it usually fails because the AWS SSO session has expired. If `env:pull` fails, or a repo with an `env:pull` script has no `.env`, run `aws-ensure <worktree name>` and then re-run `npm run env:pull`. Give `aws-ensure` and `wt-add --headless` a 10-minute Bash timeout, or run them in the background, because they may wait for Nick to log in through a dialog and the browser. If `env:pull` still fails, stop and report the error. Do not run, test or build the app without a generated `.env`.
