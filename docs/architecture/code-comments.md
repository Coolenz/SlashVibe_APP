# Code comments

A comment carries only what the code cannot express, written for a reader who has this file and nothing else. Anything that only someone who took part in the development can decode does not belong.

## What to write

- Constraints and invariants: an actor is re-entrant, a dictionary is not mutated during traversal, a single-writer assumption, who owns a lifecycle.
- Ordering dependencies: why A must precede B, and what breaks the other way round.
- External facts and their source: which file, protocol, or system behavior a decision comes from. Cite a source as file plus section name, so the reader can locate it.
- Traps that the code does not show: permission prompts, notification ordering, undocumented units.

## What not to write

Development-process narrative. The plan, the task list, and the review thread are not in the reader's hands.

- Plan step numbers: `step 3`, `第 3 步`, `五步③`.
- Task IDs used as sources: `T-007`, `F1`. An ID the reader cannot look up says nothing; at most it follows a real source in parentheses.
- Plan shorthand: `① pagination … ② rename …`.
- Old-versus-new comparisons left over from a migration.
- Protocol version and delivery-batch narrative: `v15: …`, `(since v22)`, `z7-v15`.
- Fix history and reviewer dialogue: `changed to fix …`, `used to crash here`, dated decision labels.
- A restatement of the next line of code.

## Ordering is not process

Stating a runtime ordering constraint is a good comment. Stating the order of development is not.

- Yes: `// Register the snapshot waiter first, then start the sending task (the actor is re-entrant; the order cannot be reversed).`
- No: `// Step 2 adds the waiter, step 3 adds the sending task (design.md, plan step 2).`

## Citing a source

Give the file and the section name, and state the conclusion itself. A number that is part of a code name, such as the `T1` in `T1ParallelPermissionRequestTests`, may follow the name; a number that exists only in a document is not a source.

- No: `/// Claude GUI store source (read-layer.md §2.3, row 9)`
- Yes: `/// Claude GUI sessions are read from the repository files directly, without the registry; see docs/modules/AgentMonitoring/design/agents/claude.md, section "Discovery"`

## Checklist

A comment that matches any of these is wrong:

1. Plan step numbers.
2. Task IDs in the prose.
3. `①②③` enumerations.
4. Old/new migration comparisons.
5. Fix history and dated decision labels.
6. A bare section number without a document name, or a path that does not resolve.
7. A restatement of the code.
8. Version and batch narrative.

After the narrative is removed, a comment with nothing left is deleted.

## Related

- Related: [[architecture/naming]]
