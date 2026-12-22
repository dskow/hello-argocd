<#
.SYNOPSIS
Creates the EKS cluster and ECR repository, then builds and pushes the image.
.DESCRIPTION
Safe to run again: anything that already exists is skipped.
AWS bills for the cluster until you run teardown.ps1.
.PARAMETER DryRun
Show what would be created, without creating it.
.PARAMETER Force
Skip the confirmation prompt.
#>
param(
    [string]$AwsProfile = $env:AWS_PROFILE,
    [switch]$DryRun,
    [switch]$Force
)
. "$PSScriptRoot\common.ps1"

Assert-Tools aws, eksctl, kubectl, docker

$hasCluster = Test-Cluster
$hasRepository = Test-Repository
$hasImage = $hasRepository -and [bool](Invoke-Checked {
    aws ecr list-images --repository-name $Repository --region $Region --query "imageIds[?imageTag=='$Tag'].imageTag" --output text })

$target = "$Registry/${Repository}:$Tag"
$word = @{ $true = 'exists, skip'; $false = 'CREATE' }
Write-Host "Account $Account, region $Region"
Write-Host "  EKS cluster     $Cluster  [$($word[$hasCluster])]"
Write-Host "  ECR repository  $Repository  [$($word[$hasRepository])]"
Write-Host "  Image           $target  [$($word[$hasImage])]"

if (-not $hasCluster) {
    $stacks = Get-ClusterStacks
    if ($stacks) { throw "Stacks remain from an earlier attempt: $($stacks -join ', '). Run teardown.ps1 first." }
}
if ($DryRun) { Write-Host 'Dry run: nothing created.'; return }
if (-not $Force -and -not ($hasCluster -and $hasRepository -and $hasImage)) {
    if ((Read-Host 'This creates billable AWS resources. Type yes to continue') -ne 'yes') {
        Write-Host 'Cancelled.'; return
    }
}

# Image first: it is quick, and a failure here costs nothing.
if (-not $hasRepository) {
    Invoke-Checked { aws ecr create-repository --repository-name $Repository --image-tag-mutability IMMUTABLE --region $Region --output text --query repository.repositoryUri }
}
if (-not $hasImage) {
    Invoke-Checked { docker build --platform linux/amd64 -t $target (Join-Path $Root 'app') }
    # Not "docker login": it saves to Windows Credential Manager, which rejects
    # tokens as long as ECR's. Use a private Docker config, deleted afterwards.
    $dockerHost = Invoke-Checked { docker context inspect --format '{{.Endpoints.docker.Host}}' }
    $token = Invoke-Checked { aws ecr get-login-password --region $Region }
    $auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("AWS:$token"))
    $config = Join-Path ([IO.Path]::GetTempPath()) "$Repository-docker-$PID"
    $oldConfig, $oldHost = $env:DOCKER_CONFIG, $env:DOCKER_HOST
    try {
        New-Item -ItemType Directory $config | Out-Null
        [IO.File]::WriteAllText("$config\config.json", (@{ auths = @{ $Registry = @{ auth = $auth } } } | ConvertTo-Json -Depth 4))
        $env:DOCKER_CONFIG, $env:DOCKER_HOST = $config, $dockerHost
        Invoke-Checked { docker push $target }
    } finally {
        $env:DOCKER_CONFIG, $env:DOCKER_HOST = $oldConfig, $oldHost
        if (Test-Path $config) { Remove-Item $config -Recurse -Force }
    }
}

if ($hasCluster) {
    Invoke-Checked { aws eks wait cluster-active --name $Cluster --region $Region }
    Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region }
} else {
    Invoke-Checked { eksctl create cluster -f $ClusterFile }
}
Invoke-Checked { kubectl get nodes }
Write-Host "`nDone. Next: run install-argocd.ps1."
