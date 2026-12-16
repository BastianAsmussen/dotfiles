# Global rules

- Delegate every repo search (any lookup that spans more than one known file) and every test run (any command that compiles or tests) to the Haiku 5.5 subagents (`search`, `grep`, `audit`) to keep the main context small. Read a single file you already know directly.
- For fast, low-stakes forks (reversible, a few candidates: which tool, which path or file), ask Jev instead of deliberating: `jev-choose "<state>" "<question>" value=description ...`. Follow its answer unless it prints `unsure`. Jev is an outside service: send it only what the question needs, never file contents, secrets or personal details.
