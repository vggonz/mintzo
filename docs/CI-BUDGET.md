# CI budget (private repo)

On private repositories macOS minutes count ~10× compared to Linux (≈$0.062/min macOS vs $0.006/min Linux). With the Free plan (2000 min) that leaves **≈200 macOS minutes per month** (≈300 with Pro).

## Rules

- Every workflow is `workflow_dispatch` (never on push/PR), with one exception: **Compile check**, which runs only for pushes to `check/**` branches (never main, tags or PRs). It builds the app for the device SDK without packaging an IPA (~2 billed macOS minutes, ≈$0.12) and force-pushes `summary.txt` (errors and warnings) plus the gzipped `xcodebuild.log.gz` to the orphan `ci-results` branch, so compile errors can be read with `git fetch origin ci-results` without opening the Actions UI. Use it sparingly, once per batch of compile-blind changes.
- **Release to TestFlight** (`release-testflight.yml`, see [`RELEASING.md`](RELEASING.md)) is manual and only usable with a paid Apple account. A successful run (archive + export + upload) took about 3 minutes (≈$0.19).
- `concurrency` with cancellation and `timeout-minutes` on every job.
- Cache SwiftPM/DerivedData (caching does not consume minutes).
- Artifacts with `retention-days: 3`.
- **MintzoCore** tests run locally with Docker (`./scripts/test-core.sh`) or on Linux; macOS is only used to build the app/IPA.
- Batch changes into large builds and review the code before dispatching.
- Check under Settings → Billing that the **Actions spending limit is $0** to avoid charges.

## Measurements (fill in after each build)

GitHub bills each job rounded up to whole minutes, times the macOS multiplier (10× on private repos).

| Date | Workflow | Runner | Duration | Billed (Actions min) | Notes |
|---|---|---|---|---|---|
| 2026-12-17 | Build IPA (Release) | xcode-27 (Xcode 27.1, SDK iphoneos27.1) | 1m 52s | ≈20 (2 min × 10) | Cold cache; hello app + Martin, MartinOMEMO, GRDB, WebRTC. IPA 8 MB. |
| 2026-12-17 | Build IPA (Release) | xcode-27 | 1m 48s | ≈20 (2 min × 10) | UI shell on demo data; zero compiler warnings; IPA 8.3 MB. |
| 2026-12-19 | Release to TestFlight | xcode-27 | ≈3 min (as reported by the user) | ≈30 (3 min × 10), ≈$0.19 | First successful run: archive + export + upload, local distribution certificate. The two earlier runs failed at the upload with error 90035 (cloud signing bug) and cost ≈5 min each. |

## Billing view (confirmed)

The billing page shows the included usage as a dollar credit: **$12 = 2000 Linux-equivalent minutes**. The first build cost **$0.12** (2 billed macOS minutes × $0.062), which matches the table above. At that rate the credit covers about **100 builds per month**; every extra billed minute costs $0.062, so longer builds reduce that number.

The additional spending budget is **$0**. Its meter showing 100% only means no paid overage is possible: once the $12 credit is used up, jobs are blocked instead of billed.
