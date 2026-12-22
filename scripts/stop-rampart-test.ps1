<#
.SYNOPSIS
Stops the hello app that runs with the Rampart agent.
.DESCRIPTION
Pauses Argo CD's automatic sync for hello-rampart, which would otherwise start
the app again, and scales it to zero. The API key stays in the cluster and the
plain hello app keeps running. Start it again with:
  .\scripts\deploy-rampart-test.ps1 -KeepSecret
#>
param([string]$AwsProfile = $env:AWS_PROFILE)
. "$PSScriptRoot\common.ps1"
Assert-Tools kubectl
$name = 'hello-rampart'

Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region }
if (-not (Invoke-Checked { kubectl -n argocd get application $name --ignore-not-found -o name })) {
    Write-Host "$name is not deployed. Nothing to stop."
    return
}
Invoke-Checked { kubectl -n argocd patch application $name --type merge -p 'spec: {syncPolicy: {automated: null}}' }
Invoke-Checked { kubectl -n $name scale deployment/hello --replicas=0 }
Invoke-Checked { kubectl -n $name wait --for=delete pod -l app=hello --timeout=90s }
Write-Host "`nStopped. Argo CD shows $name as OutOfSync while it is stopped."
Write-Host 'Start it again with: .\scripts\deploy-rampart-test.ps1 -KeepSecret'
