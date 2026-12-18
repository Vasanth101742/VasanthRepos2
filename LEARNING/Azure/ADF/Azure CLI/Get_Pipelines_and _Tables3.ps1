

$SubscriptionId = "c43799dd-16d5-4cda-bbe8-40d96687835e"
az account set --subscription $SubscriptionId

$ResourceGroup = "ELGI-datawh"
$FactoryName   = "ELGI-ADF"


#Method 1: API Method of Data Retrieval
# $Url = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.DataFactory/factories/$FactoryName/pipelines?api-version=2018-06-01"
# az rest --method GET --url $Url --output json


# #Method 2: Azure CLI Method of Data Retrieval
# Import-Module Az.Accounts
# Import-Module Az.DataFactory


# az datafactory factory list `
#     --resource-group $ResourceGroup `
#     --output table

#Error : 'datafactory' is misspelled or not recognized by the system.

# ==========================================
# Method 3: Azure Data Factory Discovery
# Using Azure CLI REST API
# No Az PowerShell modules required
# ==========================================

# Step 1: Azure Login
az login

# Step 2: Set Subscription
#$SubscriptionId = "<SubscriptionID>"

az account set --subscription $SubscriptionId

if ($LASTEXITCODE -ne 0) {
    throw "Unable to select Azure subscription."
}

# Step 3: Resource Group and Factory
# $ResourceGroup = "<Resourcegroup>"
# $FactoryName   = "<DataFactoryName>"

# Step 4: Get Subscription ID
$SubscriptionId = (az account show --query id -o tsv).Trim()

# Step 5: Construct REST API URL
$Url = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.DataFactory/factories?api-version=2018-06-01"

# Step 6: Retrieve Data Factories
$Result = az rest `
    --method GET `
    --url $Url `
    --output json

if ($LASTEXITCODE -ne 0) {
    throw "Unable to retrieve Data Factories."
}

$FactoryList = $Result | ConvertFrom-Json

# Step 7: Display Data Factories
$FactoryList.value |
    Select-Object name, location, id |
    Format-Table -AutoSize

# Step 8: Retrieve Pipelines
$PipelineUrl = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.DataFactory/factories/$FactoryName/pipelines?api-version=2018-06-01"

$PipelineResult = az rest `
    --method GET `
    --url $PipelineUrl `
    --output json

if ($LASTEXITCODE -ne 0) {
    throw "Unable to retrieve pipelines."
}

$PipelineList = $PipelineResult | ConvertFrom-Json

Write-Host "Total Pipelines: $($PipelineList.value.Count)"

$PipelineList.value |
    Select-Object name |
    Format-Table -AutoSize



$OutputFolder = "C:\ADF_Inventory"

New-Item -ItemType Directory -Path $OutputFolder -Force |
    Out-Null


az resource list `
    --subscription $SubscriptionId `
    --resource-type "Microsoft.DataFactory/factories" `
    --query "[].{Factory:name,ResourceGroup:resourceGroup,Location:location}" `
    --output table




az account set --subscription $SubscriptionId

az resource list `
    --subscription $SubscriptionId `
    --resource-type "Microsoft.DataFactory/factories" `
    --query "[].{Factory:name,ResourceGroup:resourceGroup,Location:location}" `
    --output table