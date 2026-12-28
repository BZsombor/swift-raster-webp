# Releasing

A release ships exactly the code that was fuzzed. Between the fuzzing and the tag, only text files may change.

1. Check that CI is green on the commit to release.
2. Fuzz that commit for 24 hours with each target of [`Fuzz/run.sh`](../Fuzz/run.sh), on Linux. Every run must end with exit code 0 and leave its `artifacts` folder empty.
3. Make a release commit that changes only text:
   - In `CHANGELOG.md`, move the entries from `[Unreleased]` to `## [<version>] - <date>`, add the link of the version and start the `[Unreleased]` link at it.
   - In `README.md`, set the version in the installation instructions.
4. Check the text. The same check runs on the tag:

   ```bash
   ./Scripts/check-release.sh <version>
   ```

5. Merge the release commit into `main` through a pull request and wait for CI on `main`.
6. Tag the commit on `main` and push the tag:

   ```bash
   git tag -a <version> -m "swift-raster-webp <version>"
   git push origin <version>
   ```

The [release workflow](../.github/workflows/release.yml) then checks that the commit is on `main` and that the texts match the version, and creates the GitHub release from the section in `CHANGELOG.md`. A version with a suffix, such as `1.0.0-rc.1`, becomes a pre-release. If the workflow fails, no GitHub release is created, but the tag is already public: do not move it, fix the cause and use the next version.

## API changes

`Scripts/check-api.sh` compares the public API of every product with a baseline, and pull requests run it against their base branch. Breaking changes are warnings until the first 1.0 tag, release candidates included. From then on they fail the check, unless they are listed in `.api-breakage-allowlist`. Delete that file after the change is merged.
