<#
.SYNOPSIS
Deploys Tetragon and the rampart-crs kernel sensor through Argo CD.
.DESCRIPTION
Asks for the Rampart server and API key, stores them in a Kubernetes secret, and
applies two Argo CD Applications: tetragon and rampart-crs. The key is never
written to a file or shown. Push this repo to GitHub first.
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
Assert-Tools kubectl
$example = Join-Path $Root 'rampart-crs\example-hello'

if (-not $KeepSecret) {
    if (-not $ServerUrl) { $ServerUrl = Read-Host 'Rampart server URL, with port' }
    if ($ServerUrl -notmatch '^https://') { throw 'The server URL must start with https://' }
    $key = Read-Host 'Rampart PRODUCTION API key for the sensor''s context' -AsSecureString
    if ($key.Length -eq 0) { throw 'No API key entered.' }
}

Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region }
if (-not $KeepSecret) {
    Set-CrsSecret $ServerUrl.TrimEnd('/') (New-Object Net.NetworkCredential('', $key)).Password.Trim()
} elseif (-not (Invoke-Checked { kubectl -n rampart-crs get secret rampart-crs --ignore-not-found -o name })) {
    throw 'There is no stored key for the sensor. Run this without -KeepSecret.'
}

Invoke-Checked { kubectl apply -f (Join-Path $example 'tetragon.yaml') -f (Join-Path $example 'rampart-crs.yaml') }
Write-Host "`nDone. It takes a minute or two. Check it with: kubectl -n rampart-crs get pods"
