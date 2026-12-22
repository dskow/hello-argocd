# Shared by the other scripts. Names, region and image tag come from the
# manifests. The account comes from the AWS sign-in: this repo is public, so
# never write the account ID into a file here.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$ClusterFile = Join-Path $Root 'cluster\cluster.yaml'

function Read-Setting([string]$File, [string]$Pattern) {
    $m = [regex]::Match([IO.File]::ReadAllText((Join-Path $Root $File)), $Pattern)
    if (-not $m.Success) { throw "Could not find '$Pattern' in $File" }
    $m.Groups
}

$Cluster = (Read-Setting 'cluster\cluster.yaml' '(?m)^  name: (\S+)')[1].Value
$Region = (Read-Setting 'cluster\cluster.yaml' '(?m)^  region: (\S+)')[1].Value
$Repository = (Read-Setting 'argocd\apps\values.yaml' '(?m)^repository: (\S+)')[1].Value
$Tag = (Read-Setting 'k8s\kustomization.yaml' 'newTag: "?([^\s"]+)')[1].Value

# Run a command and stop the script if it fails.
function Invoke-Checked([scriptblock]$Command) {
    $global:LASTEXITCODE = 0
    & $Command
    if ($LASTEXITCODE -ne 0) { throw "Command failed (exit $LASTEXITCODE): $Command" }
}

function Assert-Tools([string[]]$Names) {
    foreach ($n in $Names) {
        if (-not (Get-Command $n -ErrorAction SilentlyContinue)) {
            throw "$n is not on the PATH. Install it or open a new terminal."
        }
    }
}

function Test-Cluster {
    [bool](Invoke-Checked { aws eks list-clusters --region $Region --query "clusters[?@=='$Cluster']" --output text })
}

function Test-Repository {
    [bool](Invoke-Checked { aws ecr describe-repositories --region $Region --query "repositories[?repositoryName=='$Repository'].repositoryName" --output text })
}

function Push-Image([string]$Target) {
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
        Invoke-Checked { docker push $Target }
    } finally {
        $env:DOCKER_CONFIG, $env:DOCKER_HOST = $oldConfig, $oldHost
        if (Test-Path $config) { Remove-Item $config -Recurse -Force }
    }
}

# CloudFormation stacks eksctl made for this cluster, node groups first.
function Get-ClusterStacks {
    $q = "Stacks[?Tags[?Key=='alpha.eksctl.io/cluster-name' && Value=='$Cluster']].StackName"
    $names = Invoke-Checked { aws cloudformation describe-stacks --region $Region --query $q --output text }
    @("$names" -split '\s+' | Where-Object { $_ } | Sort-Object { $_ -eq "eksctl-$Cluster-cluster" })
}

if ($AwsProfile) { $env:AWS_PROFILE = $AwsProfile }
$env:AWS_PAGER = ''
Assert-Tools aws
$Account = Invoke-Checked { aws sts get-caller-identity --region $Region --query Account --output text }
$Registry = "$Account.dkr.ecr.$Region.amazonaws.com"
