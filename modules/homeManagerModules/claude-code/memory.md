# Global rules

- Delegate every repo search (any lookup that spans more than one known file) and every test run (any command that compiles or tests) to the Haiku 5.5 subagents (`search`, `grep`, `audit`) to keep the main context small. Read a single file you already know directly.
