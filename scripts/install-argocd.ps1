<#
.SYNOPSIS
Installs Argo CD on the cluster and hands it the Git repo to deploy.
.DESCRIPTION
Passes the ECR registry address to the root Application in the cluster, so the
AWS account ID never has to be in Git. Safe to run again.
#>
param([string]$AwsProfile = $env:AWS_PROFILE)
. "$PSScriptRoot\common.ps1"

Assert-Tools aws, kubectl
# Point kubectl at this cluster, so this cannot land on another one.
Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region }

Invoke-Checked { kubectl apply --server-side -k (Join-Path $Root 'argocd\install') }
Invoke-Checked { kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s }
$app = [IO.File]::ReadAllText((Join-Path $Root 'argocd\root.yaml')).Replace('SET_BY_INSTALL_SCRIPT', $Registry)
Invoke-Checked { $app | kubectl apply -f - }
Write-Host "`nDone. Watch progress with: kubectl -n argocd get applications -w"
