# HTML, Native API and service changes

Use this reference only for a task that crosses one of these boundaries. Keep the project's own build, dependency lock, tests and packaging. Do not execute discovered installation hooks or start services merely by opening a worktree. No external toolchain is needed to edit unrelated BSL. A project that declares these parts as [components](project-components.md) builds and checks them through `/itl-check`; an ordinary project uses its own commands.

## Pick the shortest sufficient proof

- Identify the edited inputs, the outputs they affect and the form, service or add-in that consumes them. A shared algorithm may feed two builds. A CSS change does not require recompiling an unchanged Rust engine with a verified embedded package.
- Exercise the changed behavior first with the project's fast tests. For a service-only fix with unchanged 1C behavior and contract, use the service's own tests and relevant consumer checks. No YAxUnit guide or 1C launch is needed solely for that fix. Keep any required integration evidence open until verified. For unchanged production behavior, correct an isolated test with its own tools. For an interface change verify the producer and consumer together. Do not turn normal development into an installation or load-testing campaign.
- For existing 1C work, use the branch's normal [change plan](verification-change.md) and unfiltered [final check](verification-result.md). Register only bounded project inputs through existing catalogs. An external test does not automatically enter the 1C fingerprint. Keep the checked revision, build command, relevant inputs, output digests and observed result together. Reassess after input changes. Do not claim that a build or a file hash proves runtime behavior.

## HTML field

For new or substantially redesigned UI, show a working browser mockup with safe data first. Iterate on user feedback and obtain agreement before production implementation or loading the UI into 1C. Reuse an approved version. A small correction within the agreed behavior does not restart this cycle.

Try the riskiest interaction in the target client early. Test the actual built page. Wait for page readiness, bind requests to responses and check for stale replies. Check changed visuals and actions in the browser. At the 1C boundary observe both the stored result and a fresh read in the form. A programmatic click does not prove pointer dragging, particularly on canvas. Record the client and platform actually exercised.

## Build and embed

A [component](project-components.md) that declares `embed` puts its files into 1C templates with [component-embed](component-embedding.md); do not copy them by hand. Otherwise use the project's source and supported packager. Preserve manual template edits and reconcile differences before replacing anything. Verify the inputs and require a successful build of the affected set before syncing. A failed build can leave a fresh page beside a stale engine or version file. Obtain SHA-256 from each verified output independently of its destination. For a byte-preserving template use the optional read-only comparison from the project root.

```powershell
& .\.agents\skills\1c-workflow\scripts\test-embedded-template.ps1 `
    -AssetPath $builtFile -BuildSha256 $verifiedBuildHash -TemplatePath $templateFile
```

Add `-ReadBackPath $dumpedFile` only with actual independent evidence, for example when diagnosing a stale version or qualifying a delivery in an isolated copy. The helper compares file bytes without decoding or modifying them. If a packager changes encoding or format, use its final output bytes. On mismatch check the reported layer, retain both versions, fix the build or the binding and repeat only the affected work. Never substitute the current target's hash for the expected build hash. A routine successful load alone does not call for a reverse dump.

For EDT `TextDocument`, Git may check out `Template.txt` with CRLF while the packager writes LF. Compare the previous template with its Git version using the project's text rules and resolve any manual edits. Run the project's sync only on an authorized target, then compare the packaged bytes for every affected file. A text comparison never proves a byte match. Keep `src/cf` and `src/cfe` byte-preserving.

## Native API or external service

- For a native change use the project's pinned dependencies, target architecture and SDK when required. Test new native code in a separate process before connecting it in a disposable 1C environment. Verify the actual version, a domain result, type boundaries and relevant error paths through BSL. Keep production and shared server processes out of experiments.
- Give tests their own endpoint and state. Verify instance identity and bounded readiness. After a lost response check whether the write took effect before repeating it. Use a request ID only where the service implements its semantics. Stop only the instance created by this run.
- A missing remote service, tool or compatible client affects the dependent observation. Continue independent work. Report the exact unverified behavior and the shortest recovery. Keep the existing export policy, target guards and product release requirements.
