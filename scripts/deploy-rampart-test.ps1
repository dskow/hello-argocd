<#
.SYNOPSIS
Deploys the hello app with the Rampart Python agent through Argo CD.
.DESCRIPTION
Builds and pushes the agent-ready image, asks for the Rampart server and API
key, stores them in a Kubernetes secret, and applies the Argo CD Application.
The key is never written to a file or shown. Push this repo to GitHub first.
.PARAMETER ServerUrl
Rampart server, for example https://rampart.example.com:24667
.PARAMETER KeepSecret
Use the secret already in the cluster instead of asking for a key.
#>
param(
    [string]$ServerUrl,
    [switch]$KeepSecret,
    [string]$AwsProfile = $env:AWS_PROFILE
)
. "$PSScriptRoot\common.ps1"
Assert-Tools kubectl, docker
$namespace = 'hello-rampart'
$example = Join-Path $Root 'rampart\example-hello'
$agentTag = (Read-Setting 'rampart\example-hello\kustomization.yaml' 'newTag: "?([^\s"]+)')[1].Value
$target = "$Registry/${Repository}:$agentTag"

if (-not $KeepSecret) {
    if (-not $ServerUrl) { $ServerUrl = Read-Host 'Rampart server URL, with port' }
    if ($ServerUrl -notmatch '^https://') { throw 'The server URL must start with https://' }
    $key = Read-Host 'Rampart PRODUCTION API key for this context' -AsSecureString
    if ($key.Length -eq 0) { throw 'No API key entered.' }
}

Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region }

if (-not (Invoke-Checked { aws ecr list-images --repository-name $Repository --region $Region --query "imageIds[?imageTag=='$agentTag'].imageTag" --output text })) {
    Invoke-Checked { docker build --platform linux/amd64 -t $target -f (Join-Path $example 'Dockerfile') (Join-Path $Root 'app') }
    Push-Image $target
}

if (-not (Invoke-Checked { kubectl get namespace $namespace --ignore-not-found -o name })) {
    Invoke-Checked { kubectl create namespace $namespace }
}
if (-not $KeepSecret) {
    $plain = (New-Object Net.NetworkCredential('', $key)).Password.Trim()
    $encode = { param($s) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s)) }
    $secret = @{
        apiVersion = 'v1'; kind = 'Secret'; type = 'Opaque'
        metadata = @{ name = 'rampart-agent'; namespace = $namespace }
        data = @{ 'server-url' = (& $encode $ServerUrl.TrimEnd('/')); 'api-key' = (& $encode $plain) }
    } | ConvertTo-Json -Depth 4
    # Server-side apply, so the key is not also copied into an annotation.
    Invoke-Checked { $secret | kubectl apply --server-side --force-conflicts -f - }
}

$app = [IO.File]::ReadAllText((Join-Path $example 'application.yaml')).Replace('SET_BY_SCRIPT', $Registry)
Invoke-Checked { $app | kubectl apply -f - }
Write-Host "`nDone. Check the agent with: kubectl -n $namespace logs deploy/hello -c hello | Select-String 'launch'"
