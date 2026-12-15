# The dev container

A dev container (`.devcontainer/`) carries the tools the Kubernetes deployment of [ADR 0053](../adr/0053-kubernetes-runs-the-local-topology.md) needs, so nobody installs `helm`, `kubectl` or a cluster on their own machine. All it asks of the host is a container runtime and an editor that supports dev containers (VS Code, JetBrains, or `devcontainer up`).

| Tool | Version from | Used by |
|---|---|---|
| .NET SDK | [global.json](../../global.json), through the `10.0` image | building and testing the .NET code |
| PowerShell 7 | [infra/tool-versions.psd1](../../infra/tool-versions.psd1) | every script ([ADR 0048](../adr/0048-scripts-are-powershell-7-not-bash.md)) |
| PSScriptAnalyzer, Pester | `tool-versions.psd1` | `pwsh infra/test-scripts.ps1` |
| `helm` | `tool-versions.psd1` | the chart's template tests (`helm template`, `helm lint`), which are offline |
| `kubeconform` | `tool-versions.psd1` | validating the rendered manifests |
| `bicep` | `tool-versions.psd1`, with its SHA-256 | the estate's architecture tests (`bicep snapshot`) |
| `kubectl` | `tool-versions.psd1` | the smoke script ([smoke-test-kubernetes.ps1](../../infra/smoke-test-kubernetes.ps1)) |

## Run the checks

Inside the container:

```powershell
pwsh infra/test-scripts.ps1
```

The Markdown link check of the PR gate ([coding guidelines §11](../coding-guidelines.md#11-workflow)) needs only the .NET SDK, so it runs the same here and in CI:

```bash
dotnet run infra/check-markdown-links.cs
```

It prints `file:line -> target` for every relative link whose file or directory does not exist, and exits 1 if there is one. It does not check URLs or `#anchors`, and it does not look at HTML links (`<a href>`, `<img src>`); the Markdown has none today, so add them to the checker with the first one. A link written from the repository root (`/docs/x.md`) is resolved from the root, as GitHub does. Where it differs from lychee, which it replaced: it checks only that the target exists on disk, so a gitignored or generated target passes, and the check is case-sensitive only where the file system is (Linux, so CI and the container; not macOS or Windows by default). It reads every `*.md` outside `.git`, `bin`, `obj` and `node_modules`, including hidden folders such as `.github`, where lychee skipped them and read `.gitignore`. It lists every dead link, where lychee reported a repeated link once per file. The shared code is [src/Docs/Norvia.Docs.LinkCheck](../../src/Docs/Norvia.Docs.LinkCheck), tested in `tests/Docs/Norvia.Docs.LinkCheck.UnitTests`.

## One set of versions

`infra/tool-versions.psd1` is the only place a version lives. The image build and the [CI runner image](../../.forgejo/runner-image/Dockerfile) both run `infra/install-tools.ps1`, which checks each download (and the image build, PowerShell's) against the checksum its publisher posts, so a test that passes in the container passes in CI. To bump a tool, change the manifest. CI's runner brings its own `pwsh` (7.4 or later) and, unlike the container, the Azure CLI; the Pester tests stand in for `az` when it is missing.

## Not in the container

- **A cluster.** The chart is tested offline. The Kubernetes smoke run needs a throwaway K3S (k3d or a K3S container) and starts it itself; it is not part of the image, and nobody's daily cluster lives here.
- **Docker.** Aspire's own container needs are the host's ([running-locally.md](running-locally.md)), and the container does not change how the estate runs under Aspire.
- **The Azure CLI and `azd`.** Only the scripts that deploy to Azure call them, and those are run from the host, as before.
