# Shunt token saving

- Before reading a file that may be over 350 lines in full, ask a question about it with the `bulk-reader` skill. For edits, read only the line range you need (no more than 350 lines).
- If a shunt hook blocks a read, don't try to get around it with other read commands. Run the `bulk-read` command it suggests, or narrow the range.
- For predictable boilerplate (tests, configs, stubs) that follows an existing file, use the `code-writer` skill, then review the result.
