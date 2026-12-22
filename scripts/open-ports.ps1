<#
.SYNOPSIS
Makes the hello app and Argo CD reachable on this PC until you press Ctrl+C.
.DESCRIPTION
http://localhost:8080 is the hello app, https://localhost:8443 is Argo CD.
Reconnects when kubectl loses its connection.
#>
param([string]$AwsProfile = $env:AWS_PROFILE)
$ErrorActionPreference = 'Stop'
$env:AWS_PROFILE = $AwsProfile
$forwards = @(
    @{ Url = 'http://localhost:8080'; Args = '-n istio-ingress port-forward svc/istio-ingress 8080:80' }
    @{ Url = 'https://localhost:8443'; Args = '-n argocd port-forward svc/argocd-server 8443:443' }
)
try {
    while ($true) {
        foreach ($f in $forwards) {
            if (-not $f.Process -or $f.Process.HasExited) {
                Write-Host "$(Get-Date -Format T) connecting $($f.Url)"
                $f.Process = Start-Process kubectl $f.Args -NoNewWindow -PassThru
            }
        }
        Start-Sleep 5
    }
} finally {
    $forwards | Where-Object { $_.Process -and -not $_.Process.HasExited } | ForEach-Object { Stop-Process -Id $_.Process.Id }
}
