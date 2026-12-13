# GitHub Actions

[![CI](https://github.com/AlinaPavlenk18/github-actions/actions/workflows/ci.yml/badge.svg)](https://github.com/AlinaPavlenk18/github-actions/actions/workflows/ci.yml)

A small text-utilities module used as a learning project for practicing GitHub Actions.

Includes functions to check palindromes, count words, and reverse word order in a string.

## Scripts
- `npm run build` — copies source files into `dist/`
- `npm test` — runs the test suite

## Pipeline tooling
- `bash scripts/workflow-timings.sh ci.yml docker-publish.yml`: durations of the last successful runs on `main` per run, job and step, with the slowest steps (env: `REPO`, `BRANCH`, `LIMIT`, `TOP`)
- `bash scripts/pin-actions.sh [--dry-run]`: pins every `uses: owner/repo@tag` in `.github/workflows` to the full commit SHA (`@<sha> # tag`); Dependabot keeps the pins up to date
