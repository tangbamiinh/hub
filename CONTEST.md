# Contest prep — Contextmaxxing (SubQ Savant)

Deadline: Tuesday 2026-12-15, 23:59 PT = **Wednesday 2026-12-16, 15:59 Beijing**.
Rules: https://subq.ai/contextmax/rules
Entry form: https://subq.ai/contextmax

## Entry requirements (all three)

1. Build with Savant on the SubQ API, OpenCode or Vercel.
2. Public repository, with a README that states how Savant is used.
3. X post with repo link, demo, `@subquadratic`, `#BuiltWithSavant` and `#contest`,
   plus the entry form. Post and form are both required.

Limit: three projects per person. Each entry can win one prize.

## What SuperApp does with Savant today

- Custom provider named `SubQ` resolves to `https://api.subq.ai/v1`
  (`lib/core/providers/settings_provider.dart`, `_defaultBase`).
- Model list is discovered from `/v1/models`, so `subq-savant-1.4` and `subq-snap-1.3`
  appear without a catalog update.
- SuperApp's existing long-context surfaces (context meter, compression controls, workspace
  file reads) then run against a 4M window.

- `WorkspacePacker` (`lib/core/services/workspace/workspace_packer.dart`) flattens a whole
  directory into one prompt with a deterministic policy and a token budget. At 200K the
  budget refuses to fit and the tool says so; at 4M the same call carries the project.

Honest status: the packer is the judged feature; the UI entry point is still missing. A
menu action that packs the open workspace and drops the result into the composer needs
localized strings, so it waits for a `translate.py` run on a box with the Flutter
toolchain.

## Judge-facing gaps

- [x] One feature whose demo fails on a 200K model: `tool/pack_workspace.dart`.
      The command runs: `token_estimator.dart` no longer imports the settings
      provider (image pricing moved to `image_token_estimator.dart`), so plain
      `dart run` compiles. `--max-tokens=200000` on `lib/` packs 87 of 1,551 files
      and the text now ends with a `# not packed` trailer naming the 1,464.
- [ ] UI entry point for the packer (needs l10n sync on a box with Flutter).
- [ ] Demo video, 60-90 s, showing the feature and the token count in the UI.
- [ ] README section with a measured table: model, tokens in, latency, cost.
      Landed: tree, budget, files packed/skipped, packed size, estimated tokens, wall.
      Missing: which model read it, and cost per pack.

## Repository prep before going public

- [x] AGPL-3.0 `LICENSE` kept, upstream notices intact.
- [x] `NOTICE` with the section 5(a) modification statement and the trademark position.
- [x] Fork README, upstream README preserved as `README_UPSTREAM.md`.
- [x] `fork-apk.yml` guarded: no PR trigger, repository-name gate, self-hosted runner.
- [ ] Flip visibility to public.
- [ ] Set description, topics, and a social preview image.
- [ ] Confirm the dev APK link works while logged out:
      `releases/download/dev-latest/SuperApp-dev.apk`.
- [ ] Re-enable secret scanning and push protection (Settings, Code security).
- [ ] Check branch protection on `minh`: required checks, no force push.
- [ ] Rotate anything that ever sat in a prompt: SubQ key, proxy credentials, SSH keys.
- [ ] Confirm no database, backup or keystore file is tracked: `git ls-files | grep -Ei
      '\.db$|\.jks$|key\.properties|\.env$'`.

## Security notes for a public fork

- A self-hosted runner on a public repository is a remote-code-execution surface. Keep
  `fork-apk.yml` on `push` tags and `workflow_dispatch` only. `pr-check.yml` stays on
  `ubuntu-latest`.
- Anyone may fork and rebuild. That is fine under AGPL. Do not publish a keystore.
- Third-party marks: keep the SuperApp name and icon; never imply Kelivo or SubQ endorsement.

## Eligibility, China

Excluded: Cuba, Iran, North Korea, Russia, Belarus, Syria, Crimea/Donetsk/Luhansk,
Quebec, Italy, Brazil. China is eligible. Entrant must be 18+. Non-US winners file
W-8BEN and may face US withholding on the cash part. Prize is paid in full to the lead
entrant.

## Submission checklist

- [ ] Public repo link and README section on Savant
- [ ] X post: repo + demo + tag + both hashtags
- [ ] Entry form: name, email, X handle, country, post URL, repo URL, team names
- [ ] Screenshot the post and the form confirmation
