---
name: code-writer
description: Hand boilerplate code generation to a cheap worker model that writes straight to disk. Use for tests, config, docstrings, type stubs, fixtures, or any generation where more than 80% is predictable from an existing reference file.
---

# code-writer

```bash
# Generate and write directly to the target file
__SHUNT_ROOT__/scripts/code-write --spec "<what to generate>" --reference <reference-file> --target <output-path>

# Print to stdout instead (omit --target)
__SHUNT_ROOT__/scripts/code-write --spec "<what to generate>" --reference <reference-file>
```

- `--reference` is required. Pass the existing file whose patterns, naming, and style the output should copy.
- Each call stands alone. To build on what was just generated, pass that file as the next `--reference`.
- Afterwards, review the target with targeted reads or a diff, and make small edits for the 5–20% that needs your judgment. Run the tests or linter to check it.
