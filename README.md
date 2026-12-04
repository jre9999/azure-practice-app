# Azure App Service monorepo — app + Bicep + GitHub Actions (OIDC)

```
.
├── app/                     # The client's app (sample: Node 22 / Express)
├── infra/
│   ├── main.bicep           # Entry point (resource-group scope)
│   ├── main.dev.bicepparam  # Per-environment parameters
│   ├── main.prod.bicepparam
│   └── modules/             # appservice.bicep, monitoring.bicep
├── scripts/setup-oidc.ps1   # One-time Azure ⇄ GitHub trust bootstrap
└── .github/workflows/
    ├── infra.yml            # runs when infra/** changes
    └── app.yml              # runs when app/** changes
```

**What gets deployed (per env):** Linux App Service Plan, Web App (Node 22, HTTPS-only, TLS 1.2,
FTP off, basic-auth publishing off, system-assigned identity, `/health` health check),
Log Analytics workspace, and Application Insights.

## How OIDC works here (the 30-second version)

1. The workflow has `permissions: id-token: write`, so GitHub can mint a short-lived JWT for the job.
2. `azure/login@v2` sends that JWT to Entra ID.
3. Entra checks the token's **issuer + subject + audience** against the app registration's
   *federated credentials*. If they match, it returns an Azure access token. **No client secret is stored anywhere.**

Subjects used by this repo:

| Job | Has `environment:`? | Subject Entra must trust |
|---|---|---|
| `what-if` (PRs) | no | `repo:OWNER/REPO:pull_request` |
| `deploy-dev` | `dev` | `repo:OWNER/REPO:environment:dev` |
| `deploy-prod` | `prod` | `repo:OWNER/REPO:environment:prod` |

> ⚠️ #1 gotcha: once a job declares `environment:`, the subject becomes `...:environment:<name>`,
> **not** `...:ref:refs/heads/main`. A mismatch shows up as `AADSTS700213: No matching federated identity record found`.

## Runbook

### 0. Prereqs
```powershell
az login
gh auth login
az bicep upgrade
```

### 1. Create the GitHub repo and push
```powershell
git init -b main
git add .
git commit -m "Initial monorepo: app, Bicep, workflows"
gh repo create OWNER/REPO --private --source . --push
```

### 2. Bootstrap OIDC (one time)
```powershell
./scripts/setup-oidc.ps1 -GitHubRepo OWNER/REPO -AppName sampleapp -Location eastus2
```
This creates `rg-sampleapp-dev` / `rg-sampleapp-prod`, the app registration + federated credentials,
Contributor on each RG, the `AZURE_CLIENT_ID` / `AZURE_TENANT_ID` / `AZURE_SUBSCRIPTION_ID` repo
**variables**, and the `dev` / `prod` GitHub environments.

Then in GitHub → **Settings → Environments → prod** → add **Required reviewers** (the approval gate).

### 3. First deploy — infra before app
```powershell
gh workflow run infra.yml
gh run watch
gh workflow run app.yml
gh run watch
```
After that, pushes trigger automatically: changes under `infra/**` run `infra.yml`, changes under `app/**` run `app.yml`.

### 4. Day-to-day flow
- Open a PR → `validate` (Bicep build) + `what-if` against dev for infra, `npm test` for the app.
- Merge to `main` → deploy dev → smoke test → wait for prod approval → deploy prod.

### Tear down (practice environment)
```powershell
az group delete -n rg-sampleapp-dev --yes --no-wait
az group delete -n rg-sampleapp-prod --yes --no-wait
az ad app delete --id <AZURE_CLIENT_ID>
```

## Adapting to the client's real app

| Client stack | Change |
|---|---|
| Node (different version) | `linuxFxVersion` in `appservice.bicep`, `NODE_VERSION` in `app.yml` |
| .NET | `linuxFxVersion: 'DOTNETCORE\|8.0'`; build with `dotnet publish -o out` and zip `out/` |
| Python | `linuxFxVersion: 'PYTHON\|3.12'`; set `SCM_DO_BUILD_DURING_DEPLOYMENT=true` and set an `appCommandLine` (gunicorn) |
| Static SPA (React/Vue) | Consider Azure Static Web Apps instead of App Service |
| Containerized | Azure Container Apps + ACR; push the image in CI, then `az containerapp update --image` |
| Needs secrets / DB | Add Key Vault + Key Vault references in app settings, grant the site's managed identity access. If Bicep creates role assignments, the GitHub SP also needs **User Access Administrator** (or RBAC Administrator) on the RG |

## Troubleshooting
- **`AADSTS700213` / no matching federated identity** → subject mismatch (see table above). Check `az ad app federated-credential list --id <clientId>`.
- **`AuthorizationFailed`** → role assignments can take a few minutes to propagate; rerun.
- **`az webapp deploy` 401/403** → the SP needs Contributor (or Website Contributor) on the RG; basic-auth is disabled on purpose, so publish profiles will not work.
- **App 503s after deploy** → check *Log stream* in the portal; usually the start command or `PORT` handling.
- **Site name taken** → names include `uniqueString(resourceGroup().id)`; change `appName` if it still collides.
