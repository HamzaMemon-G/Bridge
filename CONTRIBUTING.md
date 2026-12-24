# Contributing to Bridge

Build with `bash Scripts/build.sh` and run `bash Scripts/test.sh` from the project root. Keep generated binaries, profiles, private recordings, account information and network addresses out of changes.

For a routing change, test all three layouts and include a case for a protected microphone return. For timing changes report the Mac, OS, mixer rate, block size, workload, duration and underruns. Separate offline benchmarks, loopback measurements and physical device results. Include any extra buffering.

Keep allocation, blocking calls, logging and UI work outside real-time callbacks. Run `cargo fmt --check` for Rust changes. Preserve upstream notices and document driver modifications. Include only material you have the right to contribute under the project license (GPL-3.0-only).

Run `cargo fmt --check` and `bash Scripts/verify.sh` before opening a pull request. The latter builds and tests the app, expands the local driver package in a temporary folder and checks signatures and icon resources. It does not install the package. Live device tests are separate. GitHub checks use read-only repository access and contain no release or deployment step.

Edit only [the SVG master](Assets/Splice.svg) for logo geometry. Generated assets stay under target.

## Local preview build

From a Git checkout run `bash Scripts/preview.sh` after reviewing the staged files with
`git diff --cached`. Only the Git index enters the source archive. Untracked files
are excluded. The script builds and verifies that archive in a temporary folder,
then writes the setup, portable app, source ZIPs, preview guide, Git tree ID
and checksums under target. It never installs, tags, uploads or publishes.
The source audit flags common private paths, credential markers, generated
artifacts and broken Markdown file links. Review screenshots and reports manually.

Upload only `Bridge-Setup.zip`, `Bridge-Mac.zip` and `SHA256.txt`. Verify the tag matches the built tree so GitHub’s source archives contain the corresponding source.

Before publishing, test installation and removal on a clean Mac. Verify the
release checksums and confirm the security contact matches SECURITY.md. Keep source and binary archives from the same build together.

### Private reports at launch

Send security reports privately to **bridge-security@hamzamemon.me**. Maintainers should recheck delivery from a separate account after any forwarding change and restrict inbox access to the people handling reports.

GitHub private vulnerability reporting requires a public repository. The local preview does not change GitHub settings. Once the official repository is public, an administrator can enable private reports in the repository security settings. With an authenticated GitHub CLI, the equivalent command is `python3 Tools/reporting.py OWNER/REPOSITORY --enable`. Omit `--enable` for a read-only check. Neither mode creates a repository or changes visibility.

Confirm that the private report button appears for a non-maintainer. Check the notification settings for the people responsible for triage. Do not post a test report containing real security information.
