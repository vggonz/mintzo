# CI budget (private repo)

On private repositories macOS minutes count ~10× compared to Linux (≈$0.062/min macOS vs $0.006/min Linux). With the Free plan (2000 min) that leaves **≈200 macOS minutes per month** (≈300 with Pro).

## Rules

- Every workflow is `workflow_dispatch` (never on push/PR).
- `concurrency` with cancellation and `timeout-minutes` on every job.
- Cache SwiftPM/DerivedData (caching does not consume minutes).
- Artifacts with `retention-days: 3`.
- **MintzaCore** tests run locally with Docker (`./scripts/test-core.sh`) or on Linux; macOS is only used to build the app/IPA.
- Batch changes into large builds and review the code before dispatching.
- Check under Settings → Billing that the **Actions spending limit is $0** to avoid charges.

## Measurements (fill in after each build)

| Date | Workflow | Runner | Duration | Notes |
|---|---|---|---|---|
| — | — | — | — | — |
