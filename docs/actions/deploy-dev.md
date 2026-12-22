# deploy-dev

Connects to Tailscale via OAuth, installs platform-cli from a private GitHub release, and deploys to a dev environment via `platform-cli apps deploy`.

No Nix or just recipes required — the action downloads the platform-cli binary directly.

## Inputs

| Name | Default | Description |
|------|---------|-------------|
| `env` | *(required)* | Target environment name (e.g. `my-env-abc1234`) |
| `app` | `''` | Application name to deploy (mutually exclusive with `config`) |
| `version` | `''` | Application version to deploy |
| `config` | `''` | Path to a `config.yaml` to deploy (mutually exclusive with `app`) |
| `branch` | `''` | Target environment branch (defaults to main) |
| `prune` | `'false'` | Replace all existing apps instead of merging |
| `platform-cli-version` | `1.2.0-alpha.35` | Platform CLI version to install |
| `github-token` | *(required)* | GitHub token with access to `formancehq/platform-cli` releases |
| `platform-cli-client-id` | *(required)* | Platform CLI OAuth client ID |
| `platform-cli-client-secret` | *(required)* | Platform CLI OAuth client secret |
| `auth-issuer` | *(required)* | Dex auth issuer URL |
| `skip-tailscale` | `'false'` | Skip Tailscale (if already connected) |
| `ts-oauth-client-id` | *(required)* | Tailscale OAuth client ID |
| `ts-oauth-secret` | *(required)* | Tailscale OAuth secret |
| `ts-tags` | *(required)* | Tailscale tags |
| `ts-version` | `''` | Tailscale version |
| `ts-args` | `''` | Tailscale extra args |
| `ts-retry` | `''` | Tailscale retry count |
| `ts-timeout` | `''` | Tailscale timeout |

## Example: deploy a single app

```yaml
- uses: formancehq/ci/actions/deploy-dev@v1
  with:
    env: my-env-abc1234
    app: my-app
    version: v1.0.0-beta.5
    github-token: ${{ secrets.NUMARY_GITHUB_TOKEN }}
    platform-cli-client-id: ${{ secrets.PLATFORM_CLI_CLIENT_ID }}
    platform-cli-client-secret: ${{ secrets.PLATFORM_CLI_CLIENT_SECRET }}
    auth-issuer: ${{ secrets.PLATFORM_CLI_AUTH_ISSUER }}
    ts-oauth-client-id: ${{ secrets.TS_OAUTH_CLIENT_ID }}
    ts-oauth-secret: ${{ secrets.TS_OAUTH_SECRET }}
    ts-tags: ${{ vars.TS_TAGS }}
    ts-version: ${{ vars.TS_VERSION }}
    ts-args: ${{ vars.TS_ARGS }}
    ts-retry: ${{ vars.TS_RETRY }}
    ts-timeout: ${{ vars.TS_TIMEOUT }}
```

## Example: deploy from a config file

```yaml
- uses: formancehq/ci/actions/deploy-dev@v1
  with:
    env: my-dev-env-abc1234
    config: /tmp/patched-config.yaml
    github-token: ${{ secrets.NUMARY_GITHUB_TOKEN }}
    platform-cli-client-id: ${{ secrets.PLATFORM_CLI_CLIENT_ID }}
    platform-cli-client-secret: ${{ secrets.PLATFORM_CLI_CLIENT_SECRET }}
    auth-issuer: ${{ secrets.PLATFORM_CLI_AUTH_ISSUER }}
    ts-oauth-client-id: ${{ secrets.TS_OAUTH_CLIENT_ID }}
    ts-oauth-secret: ${{ secrets.TS_OAUTH_SECRET }}
    ts-tags: ${{ vars.TS_TAGS }}
```

## How it works

1. Joins the Tailscale VPN (OAuth) to reach platform-server
2. Downloads `platform-cli` binary from `formancehq/platform-cli` private release, verifies SHA-256 checksum
3. Runs `platform-cli apps deploy` with the provided inputs
4. Platform-server receives the deploy, runs the cluster generator, and commits to `platform-dev-envs`
5. Flux on the vcluster picks up the change
