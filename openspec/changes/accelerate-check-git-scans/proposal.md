# Proposal

## Why

On 13 December 2026 a fresh unchanged check on vatest spent 130.336 of 214.876 seconds in 17 Git file enumerations. In paired trials a full porcelain query without optional locks, FSMonitor or the untracked cache took 2.1–2.9 seconds versus 7.9–9.4 for one ordinary untracked scan. The [pilot evidence](evidence.md) distinguishes runner costs from enumeration.

## What Changes

- Attribute each scan to a bounded list of known operations in the existing opt-in profile.
- Use fresh, read-only Git enumeration inside branch checks. Preserve the net tracked delta and configuration coverage of ignored files. Avoid the redundant HEAD diff on a verified empty status.
- Keep every existing phase boundary, normal qualification, fallback and installed project setting. No persistent index, cache, monitor or privileged journal reader is introduced.

## Capabilities

### New Capabilities
- `check-git-enumeration` covers equivalent, observable discovery of worktree files during verification.

### Modified Capabilities

None.

## Impact

The Git path-list owner supplies one scan contract for verification and line-ending repair. The original enumeration remains available on unsupported Git behavior. No load or evidence format changes are needed. Revert the source change to restore the prior implementation. Validate with the [test plan](test-plan.md), repeated pilot measurements and the delivery owner's Targeted gate.
