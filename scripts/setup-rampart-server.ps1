<#
.SYNOPSIS
Sets up a context on the Rampart server for an agent in train mode.
.DESCRIPTION
Run it without -Workspace to see what the key can access; that changes nothing.
With -Workspace and -Context it creates the context, the train configuration and
an empty behavior model, and binds them. It asks before changing anything,
skips what is already there, and never replaces an existing configuration.
The key is never written to a file or shown.
.PARAMETER ServerUrl
Rampart server, for example https://rampart.example.com:24667
.PARAMETER Agent
python for the Python agent (default), crs for the rampart-crs kernel sensor.
Give each its own context.
.PARAMETER ConfigName
Name for the configuration on the server. Default: python-train or crs-train.
.PARAMETER StoreAgentKey
Also create the PRODUCTION key the agent uses and store it in the cluster, for
the deploy script's -KeepSecret. Needs an AWS sign-in.
#>
param(
    [string]$ServerUrl,
    [string]$Workspace,
    [string]$Context,
    [ValidateSet('python', 'crs')][string]$Agent = 'python',
    [string]$ConfigName = "$Agent-train",
    [switch]$StoreAgentKey,
    [int]$KeyDays = 90,
    [string]$AwsProfile = $env:AWS_PROFILE
)
$ErrorActionPreference = 'Stop'
$setup = @{
    python = @{ File = 'rampart\python-train.config'; Label = 'Python agent'; Deploy = 'deploy-rampart-test.ps1' }
    crs    = @{ File = 'rampart-crs\crs-train.config'; Label = 'rampart-crs sensor'; Deploy = 'deploy-rampart-crs.ps1' }
}[$Agent]
if ($Workspace -and -not $Context) { throw 'Give -Context as well as -Workspace.' }
if ($StoreAgentKey -and -not $Workspace) { throw '-StoreAgentKey needs -Workspace and -Context.' }
if ($StoreAgentKey) {
    . "$PSScriptRoot\common.ps1"
    Assert-Tools kubectl
}

if (-not $ServerUrl) { $ServerUrl = Read-Host 'Rampart server URL, with port' }
if ($ServerUrl -notmatch '^https://') { throw 'The server URL must start with https://' }
$ServerUrl = $ServerUrl.TrimEnd('/')
$secure = Read-Host 'Rampart DEVOPS API key' -AsSecureString
if ($secure.Length -eq 0) { throw 'No API key entered.' }
$headers = @{ certificateToken = (New-Object Net.NetworkCredential('', $secure)).Password.Trim() }

function Invoke-Rampart([string]$Method, [string]$Path, [hashtable]$Query = @{}, [string]$Body) {
    $pairs = $Query.GetEnumerator() | ForEach-Object { "$($_.Key)=$([Uri]::EscapeDataString([string]$_.Value))" }
    $request = @{
        Method = $Method; Uri = "$ServerUrl$Path"; Headers = $headers
        UseBasicParsing = $true; TimeoutSec = 30; MaximumRedirection = 0
    }
    if ($pairs) { $request.Uri += '?' + ($pairs -join '&') }
    if ($Body) { $request.Body = $Body; $request.ContentType = 'text/plain' }
    elseif ($Method -eq 'POST') { $request.ContentType = 'application/json' }
    try { $text = (Invoke-WebRequest @request).Content }
    catch {
        $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode }
        $hint = if ($status -in 401, 403) { ' The server refused this. The key may be wrong or expired, not a DEVOPS key, or its user may lack permission for this step.' }
        throw "$Method $Path failed: $($_.Exception.Message)$hint $($_.ErrorDetails.Message)"
    }
    if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
    try { $text | ConvertFrom-Json } catch { $text }
}

function Get-Settings([string]$Text) {
    @($Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })
}

$who = Invoke-Rampart GET '/ping/details'
$user = $who.userAccount.userName
if (-not $user) { throw 'The server did not say which user this key belongs to.' }
Write-Host "Signed in as '$user'"
if ($who.applicationContext) {
    Write-Warning "This key belongs to context '$($who.workspace.id)/$($who.applicationContext.id)', so it is a PRODUCTION key. Setup needs a DEVOPS key."
}

if (-not $Workspace) {
    foreach ($w in @(Invoke-Rampart GET '/workspace/all' | ForEach-Object { $_ })) {
        Write-Host "Workspace $($w.id)"
        foreach ($c in @(Invoke-Rampart GET '/appContext/all/v2' @{ workspaceId = $w.id } | ForEach-Object { $_ })) {
            Write-Host "  Context $($c.id)  config: $($c.configurationTag)  behavior: $($c.canonicalBehaviorTag)"
        }
    }
    Write-Host "`nNothing changed. Run again with -Workspace NAME -Context NAME to set one up."
    return
}

# What is there already
$ws = @{ workspaceId = $Workspace }
$wsContext = @{ workspaceId = $Workspace; contextId = $Context }
if ($Workspace -cnotin @(Invoke-Rampart GET '/workspace/all' | ForEach-Object { $_.id })) {
    throw "Workspace '$Workspace' does not exist, or this key cannot see it. Ask the Rampart administrator to create it."
}
$findContext = { Invoke-Rampart GET '/appContext/all/v2' $ws | ForEach-Object { $_ } | Where-Object { $_.id -ceq $Context } }
$current = & $findContext
$wanted = Get-Settings ([IO.File]::ReadAllText((Join-Path $PSScriptRoot "..\$($setup.File)")))
$hasConfig = $ConfigName -cin @(Invoke-Rampart GET '/config/all' $ws | ForEach-Object { $_.tag })
if ($hasConfig) {
    $existing = Get-Settings (Invoke-Rampart GET '/config' @{ workspaceId = $Workspace; configId = $ConfigName }).originalConfiguration
    if (Compare-Object $wanted $existing) {
        throw "Configuration '$ConfigName' already exists with different settings. Choose another name with -ConfigName."
    }
}
if ($current.configurationTag -and $current.configurationTag -cne $ConfigName) {
    throw "Context '$Context' already uses configuration '$($current.configurationTag)'. Choose another -Context, so whatever uses it is not affected."
}
$behavior = "$Context-model"

$steps = @()
if (-not $current) { $steps += , @("Create context '$Context'", { Invoke-Rampart POST '/appContext/create/v2' $wsContext }) }
if (-not $hasConfig) { $steps += , @("Create configuration '$ConfigName' (train mode)", { Invoke-Rampart POST '/config/install/v2' ($ws + @{ configId = $ConfigName }) ($wanted -join "`n") }) }
if (-not $current.configurationTag) { $steps += , @("Bind it to '$Context'", { Invoke-Rampart POST '/appContext/bind/config' ($wsContext + @{ configId = $ConfigName }) }) }
if (-not $current.canonicalBehaviorTag) {
    $steps += , @("Create behavior model '$behavior'", { Invoke-Rampart POST '/canonicalBehavior/create' ($ws + @{ canonicalBehaviorId = $behavior }) })
    $steps += , @("Bind it to '$Context'", { Invoke-Rampart POST '/appContext/bind/canonicalBehavior' ($wsContext + @{ canonicalBehaviorId = $behavior }) })
}
if ($StoreAgentKey) {
    $steps += , @("Create a PRODUCTION key for '$user', valid $KeyDays days, and store it in cluster '$Cluster'", {
        Invoke-Checked { aws eks update-kubeconfig --name $Cluster --region $Region } | Out-Null
        $expires = [DateTimeOffset]::UtcNow.AddDays($KeyDays).ToString('yyyy-MM-ddTHH:mm:sszzz')
        $agentKey = Invoke-Rampart POST '/apikey/create' @{
            user = $user; apiKeyType = 'PRODUCTION'; expirationDate = $expires
            workspace = $Workspace; context = $Context; description = "$($setup.Label), train mode"
        }
        if (-not $agentKey) { throw 'The server returned no key.' }
        if ($Agent -eq 'crs') { Set-CrsSecret $ServerUrl ([string]$agentKey) }
        else { Set-RampartSecret 'hello-rampart' $ServerUrl ([string]$agentKey) }
    })
}

if ($steps) {
    Write-Host "`nIn workspace '$Workspace' this will:"
    $steps | ForEach-Object { Write-Host "  - $($_[0])" }
    if ((Read-Host "Type 'yes' to continue") -ne 'yes') { Write-Host 'Nothing changed.'; return }
    foreach ($step in $steps) {
        Write-Host $step[0]
        $result = & $step[1]
        if ($result -is [bool] -and -not $result) { throw 'The server answered false: the step was not done.' }
    }
}

$current = & $findContext
if ($current.configurationTag -cne $ConfigName -or -not $current.canonicalBehaviorTag) {
    throw "Setup did not take effect. The server shows config '$($current.configurationTag)' and behavior '$($current.canonicalBehaviorTag)'."
}
Write-Host "`nReady: $Workspace/$Context uses '$ConfigName' (train mode) and behavior '$($current.canonicalBehaviorTag)'."
if ($StoreAgentKey) { Write-Host "Next: .\scripts\$($setup.Deploy) -KeepSecret" }
else { Write-Host 'Next: create a PRODUCTION key for this context, or run this again with -StoreAgentKey.' }
