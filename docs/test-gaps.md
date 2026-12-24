# Test gaps

Tests this repository is known to be missing. People write this list; the
`test-gaps` loop (`docs/loops.md`) takes one item per run, adds the test and
ticks the item in the same pull request.

The list is the standing intent the loop works from
(`.claude/rules/agent-autonomy.md`), so only a person adds, rewords or removes
an item. The loop only ticks one.

## Format

One line per item, under the `## Gaps` heading:

```markdown
- [ ] **short-id** `path/to/code`: the behaviour to test, as a condition and an expected result.
```

- **short-id** is unique in this file: lower-case letters, digits and hyphens.
  The loop puts it in the commit message and the pull request title.
- Name the file that holds the behaviour. A function name helps too.
- Say what must happen, not "improve coverage". The loop skips an item that
  does not say what to expect.
- One behaviour per item. Split a larger one.
- The order is the priority: the loop takes the first open item it can do.
- The loop cannot change protected paths (`PROTECTED_GLOBS` in
  `scripts/lib/unattended-path-guard.sh`), so a gap there is a person's job.

Delete ticked items whenever you like.

## Gaps

<!-- No items yet. Add yours below this line. -->
