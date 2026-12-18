$SubscriptionId = "c43799dd-16d5-4cda-bbe8-40d96687835e"
$ResourceGroup = "ELGI-datawh"
$FactoryName   = "ELGI-ADF"

# $Url = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.DataFactory/factories/$FactoryName/pipelines?api-version=2018-06-01"

# $Response = az rest `
#     --method GET `
#     --url $Url `
#     --output json 2>&1

# if ($LASTEXITCODE -ne 0) {
#     Write-Host "Azure REST API failed:" -ForegroundColor Red
#     $Response
# }
# else {
#     $PipelineData = $Response | ConvertFrom-Json

#     $PipelineData.value |
#         Select-Object name
# }




az rest --method GET `
  --url "https://management.azure.com/subscriptions/c43799dd-16d5-4cda-bbe8-40d96687835e/resourceGroups/<ResourceGroup>/providers/Microsoft.DataFactory/factories/<FactoryName>/pipelines?api-version=2018-06-01" `
  --output json


# $Url = "https://management.azure.com/subscriptions/c43799dd-16d5-4cda-bbe8-40d96687835e/resourceGroups/$ResourceGroup/providers/Microsoft.DataFactory/factories/$FactoryName/pipelines?api-version=2018-06-01"

# az rest --method GET --url $Url --output json