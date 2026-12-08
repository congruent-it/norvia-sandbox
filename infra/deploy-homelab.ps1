#Requires -Version 7.4
<#
.SYNOPSIS
    Deploys the Norvia chart to the homelab's K3s (ADR 0053): the namespace, the registry pull secret, `helm upgrade --install`, the certificates and, unless skipped, the smoke run.
.DESCRIPTION
    Run it from anywhere that has helm and kubectl and a kubeconfig for the homelab cluster:

      infra/deploy-homelab.ps1 -Tag 1a2b3c4

    It uses deploy/helm/norvia/values-homelab.yaml (base domain, registry, the `homelab-ca` ClusterIssuer, the dashboard's Ingress) and
    changes nothing outside the namespace. Steps:
      1. checks the tools, the kubectl context, that the nodes are amd64 and that the ClusterIssuer exists;
      2. makes the namespace and labels it (Pod Security, part-of);
      3. makes or updates the pull secret `forgejo-pull` from -RegistryToken (or NORVIA_REGISTRY_TOKEN). Without a token the
         secret is left as it is, and the script fails if there is none;
      4. `helm upgrade --install` with --wait;
      5. waits for every Certificate of the namespace to be Ready;
      6. runs infra/smoke-test-kubernetes.ps1 (-SkipSmoke leaves it out).
    No key or password is printed or put on a command line: the registry token goes to kubectl on its standard input. The chart
    generates the other secrets and keeps them on upgrade.
.PARAMETER Tag
    The image tag: the first 7 characters of the commit the images were built from (ADR 0056). Defaults to the short SHA of HEAD,
    which only works when Forgejo has built the images for that commit.
.PARAMETER BaseDomain
    The chart's edge.baseDomain. Defaults to norvia.home.arpa.
.PARAMETER Namespace
    Where the chart is installed. Defaults to norvia.
.PARAMETER Context
    The kubectl context to use. Left out, the current one, which is shown before anything changes.
.PARAMETER RegistryUser
    The registry's user for the pull secret. Defaults to smirking_squiggly.
.PARAMETER RegistryToken
    A token with the read:package scope. Left out, NORVIA_REGISTRY_TOKEN is used.
.PARAMETER ValuesFile
    The values file. Defaults to deploy/helm/norvia/values-homelab.yaml.
.PARAMETER TimeoutMinutes
    How long `helm --wait` and the certificate wait may take. Defaults to 15.
.PARAMETER SkipCertificateCheck
    The smoke run accepts a certificate that does not verify (this machine does not trust the homelab CA).
.PARAMETER SkipSmoke
    Leave out the smoke run.
.PARAMETER Agents
    Install with agents.enabled and add agent-mcp to the smoke run.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $Tag,
    [string] $BaseDomain = 'norvia.home.arpa',
    [string] $Namespace = 'norvia',
    [string] $Context,
    [string] $RegistryUser = 'smirking_squiggly',
    [securestring] $RegistryToken,
    [string] $ValuesFile,
    [ValidateRange(1, 120)][int] $TimeoutMinutes = 15,
    [switch] $SkipCertificateCheck,
    [switch] $SkipSmoke,
    [switch] $Agents
)
$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$chart = Join-Path $root 'deploy/helm/norvia'
if (-not $ValuesFile) { $ValuesFile = Join-Path $chart 'values-homelab.yaml' }
$pullSecret = 'forgejo-pull'
$registryHost = 'git.home.arpa'
$issuer = 'homelab-ca'

function Write-Step([string] $Message) { Write-Host "==> $Message" -ForegroundColor Cyan }

# Runs a native command, passing its output through, and stops the script when it fails (so a failure is never mistaken for a pass).
function Invoke-Native {
    param([Parameter(Mandatory)][string] $Command, [string[]] $Arguments = @(), [string] $InputText)
    if ($PSBoundParameters.ContainsKey('InputText')) { $output = $InputText | & $Command @Arguments 2>&1 } else { $output = & $Command @Arguments 2>&1 }
    if ($LASTEXITCODE -ne 0) { throw "$Command $($Arguments[0..([math]::Min(2, $Arguments.Count - 1))] -join ' ') failed (exit $LASTEXITCODE): $($output -join "`n")" }
    $output
}

# 1. Tools, cluster, issuer ---------------------------------------------------------------------------------------------------------
foreach ($tool in 'helm', 'kubectl') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool is not installed or not on the PATH." }
}
if (-not (Test-Path $ValuesFile)) { throw "Values file not found: $ValuesFile" }
$kubectl = @(); if ($Context) { $kubectl += '--context', $Context }

if (-not $Tag) {
    $Tag = (Invoke-Native git @('-C', $root, 'rev-parse', '--short=7', 'HEAD') | Select-Object -First 1).Trim()
    Write-Warning "No -Tag given: using the short SHA of HEAD ($Tag). The images exist only if Forgejo built them for that commit."
}
if ($Tag -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$') { throw "The tag '$Tag' is not a valid image tag." }
if ($Tag -eq 'latest') { Write-Warning "The application images are tagged with the short commit SHA, not 'latest' (ADR 0056): pods would stay in ImagePullBackOff." }

Write-Step 'Checking the cluster'
if (-not $Context) {
    $null = & kubectl config current-context 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'kubectl has no current context. Point KUBECONFIG at the homelab K3s kubeconfig (or pass -Context), then check it with `kubectl get nodes`.' }
}
$current = (Invoke-Native kubectl ($kubectl + @('config', 'current-context')) | Select-Object -First 1).Trim()
Write-Host "    context: $current, namespace: $Namespace, tag: $Tag, domain: $BaseDomain"
$architectures = Invoke-Native kubectl ($kubectl + @('get', 'nodes', '-o', 'jsonpath={.items[*].status.nodeInfo.architecture}'))
if (($architectures -join ' ') -notmatch 'amd64') { throw "No amd64 node (found: $($architectures -join ' ')). SQL Server and the Service Bus emulator have no ARM images." }
Invoke-Native kubectl ($kubectl + @('get', 'clusterissuer', $issuer)) | Out-Null
$ready = Invoke-Native kubectl ($kubectl + @('get', 'clusterissuer', $issuer, '-o', 'jsonpath={.status.conditions[?(@.type=="Ready")].status}'))
if (($ready -join '') -ne 'True') { throw "The ClusterIssuer '$issuer' is not Ready. See docs/operations/kubernetes.md#https-on-the-homelab." }

# 2. Namespace -----------------------------------------------------------------------------------------------------------------------
Write-Step "Namespace $Namespace"
if ($PSCmdlet.ShouldProcess($Namespace, 'create and label the namespace')) {
    $yaml = Invoke-Native kubectl ($kubectl + @('create', 'namespace', $Namespace, '--dry-run=client', '-o', 'yaml'))
    Invoke-Native kubectl ($kubectl + @('apply', '-f', '-')) -InputText ($yaml -join "`n") | Out-Null
    Invoke-Native kubectl ($kubectl + @('label', 'namespace', $Namespace, '--overwrite',
            'app.kubernetes.io/part-of=norvia', 'pod-security.kubernetes.io/enforce=baseline', 'pod-security.kubernetes.io/warn=restricted')) | Out-Null
}

# 3. Pull secret ---------------------------------------------------------------------------------------------------------------------
Write-Step "Pull secret $pullSecret"
$token = if ($RegistryToken) { [System.Net.NetworkCredential]::new('', $RegistryToken).Password } else { $env:NORVIA_REGISTRY_TOKEN }
if ($token) {
    if ($PSCmdlet.ShouldProcess($pullSecret, 'create or update the registry pull secret')) {
        $auth = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${RegistryUser}:$token"))
        $dockerConfig = @{ auths = @{ $registryHost = @{ username = $RegistryUser; password = $token; auth = $auth } } } | ConvertTo-Json -Depth 5 -Compress
        $manifest = @{
            apiVersion = 'v1'; kind = 'Secret'; type = 'kubernetes.io/dockerconfigjson'
            metadata   = @{ name = $pullSecret; namespace = $Namespace }
            stringData = @{ '.dockerconfigjson' = $dockerConfig }
        } | ConvertTo-Json -Depth 5
        Invoke-Native kubectl ($kubectl + @('apply', '-f', '-')) -InputText $manifest | Out-Null
        Write-Host '    created or updated'
    }
} else {
    $existing = & kubectl @kubectl get secret $pullSecret -n $Namespace -o name 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $existing) {
        throw "No registry token and no secret '$pullSecret' in '$Namespace'. Pass -RegistryToken or set NORVIA_REGISTRY_TOKEN (a read:package token)."
    }
    Write-Host '    left as it is (no token given)'
}

# 4. Helm ----------------------------------------------------------------------------------------------------------------------------
Write-Step "helm upgrade --install norvia (image tag $Tag)"
$helmArguments = @('upgrade', '--install', 'norvia', $chart, '--namespace', $Namespace, '--values', $ValuesFile,
    '--set', "image.tag=$Tag", '--set', "edge.baseDomain=$BaseDomain", '--wait', '--timeout', "${TimeoutMinutes}m")
if ($Agents) { $helmArguments += '--set', 'agents.enabled=true' }
if ($Context) { $helmArguments += '--kube-context', $Context }
if ($PSCmdlet.ShouldProcess("release norvia in $Namespace", 'helm upgrade --install')) {
    Invoke-Native helm $helmArguments | Out-Host

    # 5. Certificates ----------------------------------------------------------------------------------------------------------------
    Write-Step 'Waiting for the certificates'
    Invoke-Native kubectl ($kubectl + @('wait', '--for=condition=Ready', 'certificate', '--all', '-n', $Namespace, "--timeout=${TimeoutMinutes}m")) | Out-Host
    Write-Host "    https://tms-web.$BaseDomain, https://integration-console-web.$BaseDomain, https://aspire-dashboard.$BaseDomain"
}

# 6. Smoke run -----------------------------------------------------------------------------------------------------------------------
if ($SkipSmoke) {
    Write-Step 'Smoke run skipped (-SkipSmoke)'
} elseif ($WhatIfPreference) {
    Write-Step 'Smoke run not run (-WhatIf)'
} else {
    Write-Step 'Smoke run'
    $smoke = @{ BaseDomain = $BaseDomain; Namespace = $Namespace }
    if ($SkipCertificateCheck) { $smoke.SkipCertificateCheck = $true }
    if ($Agents) { $smoke.Agents = $true }
    & (Join-Path $PSScriptRoot 'smoke-test-kubernetes.ps1') @smoke
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { throw "The smoke run failed (exit $LASTEXITCODE)." }
}

Write-Step 'Done'
