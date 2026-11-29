---
doc_type: index
status: accepted
project: slashvibe
tags:
  - architecture
  - methodology
---

# Global Methodology

This directory records repo-wide paradigm rules: how to build anything, independent of any specific capability. Newcomers read it once to understand the "rules".

## Current Documents

1. [Layer Isolation and Architecture Guidance](layer-guidance.md): DDD layering, OS framework boundaries, domain errors, port ownership, concurrency, composition root, Domain directory conventions, boundary check scripts.
2. [Naming Principles](naming.md): the three principles (one thing one name, the name matches what it does, change in one place), the word-order rule (the same words in only one order), the cross-layer contract words, and what a rename does not touch.
3. [Layered Test Architecture](testing.md): the four test layers and assertion surfaces, fixture placement rules (synthetic ones go into `Tests/Fixtures/`, real captures stay private), where test cases land and their source (pinning a contract or guarding against a pitfall), case boundaries and budget, and the target state of mock-LLM end-to-end tests.

## Relationship to modules

`architecture/` = global methodology (the paradigm whose wording does not change when you swap an adapter); `modules/<capability>/` = capability architecture (how a given capability works).

## Related

- Related: [[adr/0003-retain-four-target-layout]]
