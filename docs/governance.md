# Documentation rules

A document answers one question and reads on its own. This page says what may enter `docs/`, which kind of document to write, how long it may be, and what checks it.

## Principles

1. **Presence means adopted.** A document under `docs/` describes how the system works today; existing here is what adoption means, and no approval state is tracked. A design that is not in the code yet stays out of `docs/` — put it in an issue or a draft PR, and bring the document in the change that lands the code. A design that is replaced or retired is updated in place or deleted outright; git history keeps the past. The one exception: a contract whose other side is not built yet, or a target design kept for the next step, may stay while its body says plainly, in the first paragraph, what is not in place.
2. **One document, one question.** The title is the question.
3. **Every page stands alone.** Readers arrive from search, not from the first page. Give the context a newcomer needs on the page, then link onward.
4. **Conclusion first.** The first sentence of a document and of each section is its conclusion.
5. **Short by default.** Write only what a reader cannot recover cheaply from the code. Past the budget, split the topic.
6. **Indexes give a reading order.** The newcomer path is the one place that reads like a textbook.

The kinds follow [Diátaxis](https://diataxis.fr). The page-alone rule follows Mark Baker's *Every Page Is Page One*. Conclusion first follows Barbara Minto's *Pyramid Principle*.

## Kinds of document

The kind follows the path; no front matter declares it. A document under `docs/architecture/` or `docs/modules/` is an explanation unless it is `overview.md`, or declares `kind: reference`.

| Kind | The reader's question | Where | Budget |
|---|---|---|---|
| `index` | Where do I start, and in what order? | `README.md` in `docs/` and in each folder | 100 lines |
| `overview` | What does this module own, and what is its contract? | `overview.md` under `docs/architecture/` or `docs/modules/` | 120 lines |
| `explanation` | How does it work, and why this way? | any other document under `docs/architecture/`, `docs/modules/` | 180 lines |
| `reference` | What exactly is the contract? | protocol and format documents, declared with `kind: reference` | none; tables first |
| `adr` | Why this choice over the alternatives? | `docs/adr/` | 100 lines |
| `pitfall` | What went wrong, and how is it avoided? | `docs/pitfalls/` | 80 lines |

A budget counts non-blank lines outside the front matter and code blocks.

How-to content — building, releasing, contributing — lives in `Scripts/README.md` and `CONTRIBUTING.md`, outside these rules.

## Front matter

There is none to maintain. The kind is derived from the path (table above). The only field a document may declare is `kind: reference`; no other field is read, and there is no status — presence means adopted.

## Skeleton

Each kind keeps its section headings, in this order:

- `adr`: Context, Decision, Consequences.
- `pitfall`: Symptom, Root cause, Clues, Rules.
- `index`: a reading-order section.
- `overview.md`: Responsibilities, Core Contract.

The pitfall headings may be in Chinese with the same meaning (`症状` / `根因` / `判断线索` / `规避规则`). A skeleton heading may carry a qualifier in parentheses after its name.

Other documents choose their own sections, each led by its conclusion. A document past 120 lines with six or more sections and no subsections reads as flat; add a level instead of another section.

## Links

- One fact lives in one document. Link to it; do not restate it.
- In prose, link with a relative Markdown link. In `## Related`, the last section, a wikilink is fine.
- A link resolves: the file exists and the anchor names a heading of it.

## Checks

`./Scripts/checks/check_docs.sh --report` lists what breaks these rules. `run_tests.sh` runs it in report mode before the tests. Once the report is clean, it switches to failing.
