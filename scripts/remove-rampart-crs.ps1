<#
.SYNOPSIS
Removes the rampart-crs sensor and Tetragon from the cluster.
.DESCRIPTION
Deletes both Argo CD Applications and what they deployed. The API key stays in
the cluster, so this puts them back:
  .\scripts\deploy-rampart-crs.ps1 -KeepSecret
#>
param([string]$AwsProfile = $env:AWS_PROFILE)
. "$PSScriptRoot\common.ps1"
Assert-Tools kubectl

Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region }
# The sensor first: its kernel-call policy needs Tetragon to be cleaned up.
foreach ($name in 'rampart-crs', 'tetragon') {
    Invoke-Checked { kubectl -n argocd delete application $name --ignore-not-found --timeout=180s }
}
Write-Host "`nRemoved. The API key is still in namespace rampart-crs."
