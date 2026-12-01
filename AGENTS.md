# Maintainer guide

- Catalog package name is `canbus` (`socketcan` was taken by an abandoned 2015 third-party entry); the collection and `(require canbus)` match it. Keep repo, package and collection names consistent in docs.
- Keep the library at the Linux SocketCAN frame boundary.
- Keep kernel interface configuration, diagnostics and consumer policy outside the package.
- Prefer deterministic fixtures and virtual CAN for automated tests. Track physical adapter evidence separately.
- Keep both READMEs in sync. Ship public API changes with reference docs and tests.
- Before release, verify clean package install, tests, dependency declarations and documentation.
- Record decisions and consumer adoption evidence in the implementation issue.

## 常用命令

```bash
raco pkg install --auto --batch --link "$(pwd)"
raco test . test/*.rkt   # directory args skip test/ (test-omit-paths)
raco setup --check-pkg-deps canbus
```
