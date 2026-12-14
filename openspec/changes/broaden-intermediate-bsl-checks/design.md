# Design

## Context

The first pilot required an explicit option, a single non-global common module, simple syntax and a specific optional compiler. OneScript rejected correct 1C constructs, including managed-form contexts, and missed two confirmed native errors. An earlier user decision permits that risk only for the intermediate copy.

## Goals / Non-Goals

Choose the existing mode by task purpose. Broaden support for common modules, managed forms, object, manager and record-set modules. Keep ownership, deployment, timeout, rollback and final evidence rules. Do not initialize a new runtime or trust a partial result for acceptance.

## Decisions

- Route milestones through the existing compact command. The direct command keeps its default. Both the installed agent instructions and the generated command must agree on when to use the option.
- Retain exact list, Git tree and byte checks. Allow an entire group, within the shared load analysis budget. Evaluate each executable module and each accompanying equivalent edit. Single-file and per-module pilot thresholds are removed.
- Keep static analysis local. Check balanced method boundaries, strings, delimiters and directives. Recognize managed form annotations and existing conditional sections. Preserve public signatures and existing call boundaries. Additions of ordinary private helpers may qualify. The same structural check applies with or without OneScript installed. Skip balanced region markers only in the provisional comparison. Preserve conditional compilation directives. Detect incomplete statements and malformed blocks locally. Any structural failure selects native checking. The final check still covers types and contexts which a local parse cannot prove. A second configuration would require reproducing global exports, form context and metadata.
- Use the existing intermediate marker and final path. Keep application-module entry points, changes to metadata wiring, releases, extension loads and foreign targets on their original route. No new backup or global state.

## Risks / Trade-offs

Broader intermediate admission can allow invalid BSL into the copy. A static green result never guarantees compilation. Correct the source and repeat the normal check if needed. Unknown input returns to native checks. No change to platform settings or permanent coordinator is required. Reverting the package invalidates the environment hash and preserves the previous pending format.
