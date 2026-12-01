# Maintainer guide

- Keep the library at the Linux SocketCAN frame boundary.
- Keep kernel interface configuration, diagnostics and consumer policy outside the package.
- Prefer deterministic fixtures and virtual CAN for automated tests. Track physical adapter evidence separately.
- Keep both READMEs in sync. Ship public API changes with reference docs and tests.
- Before release, verify clean package install, tests, dependency declarations and documentation.
- Record decisions and consumer adoption evidence in the implementation issue.
