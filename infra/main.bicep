// Entry point — deployed at resource-group scope by the infra workflow.
targetScope = 'resourceGroup'

@description('Short app name, used to build resource names.')
@minLength(3)
@maxLength(12)
param appName string

@allowed(['dev', 'prod'])
param environment string

param location string = resourceGroup().location

@description('App Service Plan SKU, e.g. B1 for dev, P0v3 for prod.')
param skuName string = 'B1'

var suffix = uniqueString(resourceGroup().id)
var tags = {
  app: appName
  env: environment
  managedBy: 'bicep'
}

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    name: '${appName}-${environment}'
    location: location
    tags: tags
  }
}

module web 'modules/appservice.bicep' = {
  name: 'web'
  params: {
    planName: 'asp-${appName}-${environment}'
    siteName: 'app-${appName}-${environment}-${suffix}'
    location: location
    skuName: skuName
    environment: environment
    appInsightsConnectionString: monitoring.outputs.appInsightsConnectionString
    tags: tags
  }
}

// Consumed by the app workflow so it knows where to deploy
output webAppName string = web.outputs.siteName
output webAppUrl string = 'https://${web.outputs.defaultHostName}'
