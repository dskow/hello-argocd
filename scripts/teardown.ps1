<#
.SYNOPSIS
Permanently deletes the EKS cluster and the ECR repository with its images.
.DESCRIPTION
Safe to run again: anything already gone is skipped. Local files, Git and
other AWS resources are not touched.
.PARAMETER KeepRepository
Delete the cluster but keep the ECR repository and images.
.PARAMETER DryRun
Show what would be deleted, without deleting it.
.PARAMETER Force
Skip the confirmation prompt.
#>
param(
    [string]$AwsProfile = $env:AWS_PROFILE,
    [switch]$KeepRepository,
    [switch]$DryRun,
    [switch]$Force
)
. "$PSScriptRoot\common.ps1"

Assert-Tools aws, eksctl, kubectl

$hasCluster = Test-Cluster
$stacks = @(Get-ClusterStacks)
$deleteRepository = -not $KeepRepository -and (Test-Repository)

Write-Host "Account $Account, region $Region. To delete:"
if ($hasCluster) { Write-Host "  EKS cluster     $Cluster, and everything running in it" }
foreach ($s in $stacks) { Write-Host "  Stack           $s" }
if ($deleteRepository) { Write-Host "  ECR repository  $Repository, and all its images" }
if (-not ($hasCluster -or $stacks -or $deleteRepository)) { Write-Host '  Nothing found.'; return }
if ($DryRun) { Write-Host 'Dry run: nothing deleted.'; return }
if (-not $Force) {
    if ((Read-Host "This cannot be undone. Type $Cluster to continue") -ne $Cluster) {
        Write-Host 'Cancelled.'; return
    }
}

if ($hasCluster) {
    # Load balancers made by Kubernetes are not in eksctl's stacks. Left behind,
    # they keep billing and block deletion of the VPC. A private kubeconfig makes
    # sure these commands can only reach this cluster.
    $kubeconfig = Join-Path ([IO.Path]::GetTempPath()) "$Cluster-teardown-$PID.yaml"
    try {
        Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region --kubeconfig $kubeconfig }
        $q = '{range .items[?(@.spec.type=="LoadBalancer")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'
        # Windows PowerShell drops inner quotes in arguments unless escaped.
        if ($PSVersionTable.PSVersion.Major -lt 7) { $q = $q.Replace('"', '\"') }
        $services = @(Invoke-Checked { kubectl --kubeconfig $kubeconfig get services -A -o "jsonpath=$q" } | Where-Object { $_ })
        if ($services) {
            # Stop Argo CD first, or it would recreate what is deleted here.
            $controller = 'statefulset/argocd-application-controller'
            if (Invoke-Checked { kubectl --kubeconfig $kubeconfig -n argocd get $controller --ignore-not-found -o name }) {
                Invoke-Checked { kubectl --kubeconfig $kubeconfig -n argocd scale $controller --replicas=0 }
                $label = 'app.kubernetes.io/name=argocd-application-controller'
                $deadline = (Get-Date).AddMinutes(2)
                while (Invoke-Checked { kubectl --kubeconfig $kubeconfig -n argocd get pods -l $label -o name }) {
                    if ((Get-Date) -gt $deadline) { throw 'Argo CD controller did not stop within 2 minutes.' }
                    Start-Sleep -Seconds 3
                }
            }
            foreach ($s in $services) {
                $ns, $name = $s -split '/'
                Invoke-Checked { kubectl --kubeconfig $kubeconfig -n $ns delete service $name --wait --timeout=300s }
            }
        }
    } finally {
        if (Test-Path $kubeconfig) { Remove-Item $kubeconfig }
    }
    Invoke-Checked { eksctl delete cluster -f $ClusterFile --disable-nodegroup-eviction --wait }
}

# Stacks can outlive the cluster if creating or deleting it failed part-way.
foreach ($s in @(Get-ClusterStacks)) {
    Write-Host "Deleting leftover stack $s"
    Invoke-Checked { aws cloudformation delete-stack --stack-name $s --region $Region }
    Invoke-Checked { aws cloudformation wait stack-delete-complete --stack-name $s --region $Region }
}

if ($deleteRepository) {
    Invoke-Checked { aws ecr delete-repository --repository-name $Repository --region $Region --force --output text --query repository.repositoryName }
}
Write-Host "`nDone. Cluster$(if ($deleteRepository) { ' and ECR repository' }) deleted."
