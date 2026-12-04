# deploy-tag

Adds a deploy tag, `<version>.<suffix>`, to images that are already published, once the
build may be deployed. `v3.21.3-dev.8.g1a2b3c4.main` points to the same manifest as
`v3.21.3-dev.8.g1a2b3c4`.

Run it in the job that waits for the tests of a `main` build. Pull request builds and builds
whose tests failed keep their development version ([dev-version](dev-version.md), RFC-0013)
but never get a deploy tag, so a tool that deploys the latest build by tag can follow the
deploy tags only. Kargo does this for the staging cluster `eks-formance-staging-euw1-01`:
each module's Warehouse in `formancehq/infra2` subscribes to the tags ending in `.main`, and
deploys the version without the suffix.

The deploy tag adds one prerelease identifier to the version, so it is still SemVer, sorts
like its version among the other deploy tags, and keeps `dev` as its first prerelease
identifier: consumers that exclude development builds by that identifier also exclude deploy
tags.

The action:

1. checks that the version is a SemVer prerelease with a leading `v`, and the suffix an
   alphanumeric identifier;
2. reads the digest of every `<image>:<version>`, and fails before tagging anything when one
   is missing;
3. pushes `<image>:<version>.<suffix>` for each image with
   `docker buildx imagetools create --prefer-index=false` (no rebuild, and a single image
   manifest is not wrapped in a new index), and fails unless it points to the same digest.

The runner needs docker with the buildx plugin and jq, as the Namespace runners have.

## Inputs

| Name | Default | Description |
|------|---------|-------------|
| `images` | *(required)* | Images without tag (one per line) |
| `version` | *(required)* | Published tag, a SemVer prerelease (the `dev-version` or `go-build.yml` `version` output) |
| `suffix` | `main` | Prerelease identifier appended to the version |
| `token` | *(required)* | GitHub token for GHCR, with write access to the images |
| `login-username` | `github.actor` | GHCR login username |

## Outputs

| Name | Description |
|------|-------------|
| `tag` | Deploy tag added to the images (`v3.21.3-dev.8.g1a2b3c4.main`) |

## Example

In the module's `main.yml`, in the job that already waits for the build and the tests:

```yaml
Deploy:
  if: github.ref == 'refs/heads/main'
  needs:
    - GoReleaser
    - Tests
  steps:
    - uses: formancehq/ci/actions/deploy-tag@v1
      with:
        images: |
          ghcr.io/formancehq/operator
          ghcr.io/formancehq/operator-utils
        version: ${{ needs.GoReleaser.outputs.version }}
        token: ${{ secrets.NUMARY_GITHUB_TOKEN }}
```

## Tests

`tests/deploy-tag/run.sh` (bash and jq, with a fake docker) covers tagging one and several
images, indexes and single image manifests, prerelease bases, custom suffixes, invalid
inputs, unpublished versions, a missing buildx, and a deploy tag that would not point to the
same manifest.
