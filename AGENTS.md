# FlClash Horizon

- Work on `horizon` for development and releases. Keep `main` as the upstream reference. Keep the independent snapshot history. Port source changes selectively without merging upstream history. Review core and submodule changes separately.
- Keep account and subscription features in `lib/my_plan/`, with focused tests in `test/my_plan/`. Preserve upstream licensing, attribution and package identifiers.
- This repository is public. Use reserved example domains and documentation addresses in fixtures. Keep local instructions, machine paths, credentials, signing files and deployment details out of commits, logs and releases.
- Check the Git author, committer, remote and acting GitHub account before publishing. Use the authorized fork identity. On workstations configured with the local `git fork` alias, use `git fork api user --jq .login` to verify the acting account. A plain `gh` command may use a different account.
- Run the relevant Flutter tests and the Go core tests locally. Use safe mode on shared development machines. Never switch a user's system proxy for a test.
- Publish only with explicit approval. With explicit approval, push a new vX.Y.Z-horizon.N tag matching pubspec.yaml on a reviewed `horizon` commit to trigger the read-only build. Keep Android signing identity stable. Do not publish test builds.
