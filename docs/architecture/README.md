# Global Methodology

This directory records repo-wide paradigm rules: how to build anything, independent of any specific capability. Read it once; come back for the details.

## Reading order

1. [Layer Isolation and Architecture Guidance](layer-guidance.md): what each target may depend on, and the rules that keep the layers apart.
2. [State and Data Flow](state-and-data-flow.md): where business truth lives and how a change reaches its observers.
3. [Testability](testability.md): what makes code cheap to test, within a complexity budget.
4. [Layered Testing](testing.md): the three layers of tests and what each one answers.
5. [Naming Principles](naming.md) and [Code Comments](code-comments.md), when you name or comment something.

## Documents

| Document | Holds |
|---|---|
| [Layer Isolation and Architecture Guidance](layer-guidance.md) | The dependency matrix, OS framework boundaries, domain errors, port ownership, logging, concurrency and stream shape, composition root, Domain directory conventions, the boundary check script |
| [State and Data Flow](state-and-data-flow.md) | Business truth in Application coordinators, one mutation one publish over `@Published` or a subscription method, effects before the publish, re-entrant and recoverable flows |
| [Testability](testability.md) | Six rules and their budget, and what they mean per layer |
| [Layered Testing](testing.md) | Unit, integration and end-to-end tests: scope, what each covers, where tests and fixtures live |
| [Naming Principles](naming.md) | One thing one name, the word-order rule, the cross-layer contract words, what a rename does not touch |
| [Code Comments](code-comments.md) | What a comment carries, and the process narrative it leaves out |

## Relationship to modules

`architecture/` is global methodology: the paradigm whose wording does not change when you swap an adapter. `modules/<capability>/` is capability architecture: how a given capability works.

## Related

- Related: [[adr/0001-macos-app-as-business-source]]
- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[adr/0010-host-device-contract-separation]]
