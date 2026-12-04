<#
.SYNOPSIS
  One-time bootstrap: lets GitHub Actions log in to Azure with OIDC (no client secrets).

.DESCRIPTION
  1. Creates a resource group per environment.
  2. Creates an Entra ID app registration + service principal for GitHub.
  3. Adds federated credentials that trust tokens from THIS repo only:
       - environment:dev   -> deploy jobs that use `environment: dev`
       - environment:prod  -> deploy jobs that use `environment: prod`
       - pull_request      -> the what-if preview job on PRs
  4. Grants the service principal Contributor on each resource group (not the subscription).
  5. Creates the GitHub environments and sets AZURE_* repo variables via the gh CLI.

  Prereqs: `az login` (as someone who can create app registrations and assign roles,
  e.g. Owner or User Access Administrator on the subscription) and `gh auth login`.

.EXAMPLE
  ./scripts/setup-oidc.ps1 -GitHubRepo "my-org/client-webapp" -AppName sampleapp -Location eastus2
#>
param(
  [Parameter(Mandatory)] [string] $GitHubRepo,          # "owner/repo"
  [string]   $AppName      = 'sampleapp',               # must match appName in infra/*.bicepparam
  [string]   $Location     = 'eastus2',
  [string[]] $Environments = @('dev', 'prod')
)

$ErrorActionPreference = 'Stop'

$account        = az account show | ConvertFrom-Json
$subscriptionId = $account.id
$tenantId       = $account.tenantId
Write-Host "Subscription: $($account.name) ($subscriptionId)" -ForegroundColor Cyan

# --- 1. Resource groups -------------------------------------------------------
$rgIds = @{}
foreach ($env in $Environments) {
  $rg = "rg-$AppName-$env"
  Write-Host "Creating resource group $rg"
  $rgIds[$env] = (az group create --name $rg --location $Location --tags app=$AppName env=$env | ConvertFrom-Json).id
}

# --- 2. App registration + service principal ----------------------------------
$displayName = "gh-$($GitHubRepo.Replace('/', '-'))"
$appId = az ad app list --display-name $displayName --query "[0].appId" -o tsv
if (-not $appId) {
  Write-Host "Creating app registration $displayName"
  $appId = az ad app create --display-name $displayName --query appId -o tsv
}
$spId = az ad sp list --filter "appId eq '$appId'" --query "[0].id" -o tsv
if (-not $spId) {
  $spId = az ad sp create --id $appId --query id -o tsv
}

# --- 3. Federated credentials -------------------------------------------------
# The subject must match the token GitHub issues EXACTLY. Key gotcha: when a job
# declares `environment: X`, the subject is ...:environment:X (not ...:ref:refs/heads/main).
$subjects = @{}
foreach ($env in $Environments) { $subjects["env-$env"] = "repo:${GitHubRepo}:environment:$env" }
$subjects['pull-request'] = "repo:${GitHubRepo}:pull_request"

$existing = az ad app federated-credential list --id $appId --query "[].name" -o tsv
foreach ($name in $subjects.Keys) {
  if ($existing -contains $name) { Write-Host "Federated credential $name exists"; continue }
  $tmp = New-TemporaryFile
  @{
    name      = $name
    issuer    = 'https://token.actions.githubusercontent.com'
    subject   = $subjects[$name]
    audiences = @('api://AzureADTokenExchange')
  } | ConvertTo-Json | Set-Content -Path $tmp -Encoding utf8
  Write-Host "Adding federated credential $name -> $($subjects[$name])"
  az ad app federated-credential create --id $appId --parameters "@$tmp" | Out-Null
  Remove-Item $tmp
}

# --- 4. RBAC: Contributor scoped to each resource group -----------------------
foreach ($env in $Environments) {
  Write-Host "Granting Contributor on $($rgIds[$env])"
  az role assignment create --assignee-object-id $spId --assignee-principal-type ServicePrincipal `
    --role Contributor --scope $rgIds[$env] | Out-Null
}

# --- 5. GitHub side ----------------------------------------------------------
# These IDs are identifiers, not secrets — OIDC means there is no secret to store.
gh variable set AZURE_CLIENT_ID       --repo $GitHubRepo --body $appId
gh variable set AZURE_TENANT_ID       --repo $GitHubRepo --body $tenantId
gh variable set AZURE_SUBSCRIPTION_ID --repo $GitHubRepo --body $subscriptionId
foreach ($env in $Environments) {
  gh api --method PUT "repos/$GitHubRepo/environments/$env" | Out-Null
  Write-Host "GitHub environment '$env' ready"
}

Write-Host "`nDone. Next: in GitHub > Settings > Environments > prod, add Required reviewers." -ForegroundColor Green
Write-Host "Client ID: $appId"
