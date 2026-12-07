---
name: bulk-reader
description: Hand bulk file reading to a cheap worker model so large files never enter your context. Use when you need to understand a file over 350 lines, answer a question across 3 or more files, summarize a large diff or log, or when a shunt hook blocked a read and told you to use bulk-reader.
---

# bulk-reader

```bash
__SHUNT_ROOT__/scripts/bulk-read --question "<specific question>" --paths <file1> [<file2> ...]
```

- Ask a specific question ("list every exported function with its line number"), not "explain this file".
- Each call stands alone. For a follow-up, call it again with the same `--paths`. The files go to the worker model, never into your context, so sending them again costs you nothing.
- The worker answers from a summary, so check exact line numbers or values with a targeted read (no more than 350 lines) before you edit.
- Don't use it for debugging that needs your own reasoning over exact code, or for files under 350 lines. Read those directly.
- stderr shows the backend used and the estimated tokens saved.
