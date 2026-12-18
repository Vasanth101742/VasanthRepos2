
# ============================================
# Azure Data Factory Pipeline and Table Inventory
# ============================================

Import-Module Az.Accounts
Import-Module Az.DataFactory

Connect-AzAccount

Set-AzContext -SubscriptionId "c43799dd-16d5-4cda-bbe8-40d96687835e"

$ResourceGroup = "ELGI-datawh"
$FactoryName   = "ELGI-ADF"
$OutputCsv     = "C:\ADF\ADF_Pipeline_Table_Inventory.csv"

# Convert object values to readable strings
function Format-Value {
    param($Value)

    if ($null -eq $Value) { return "" }

    if ($Value -is [System.String]) {
        return $Value
    }

    return ($Value | ConvertTo-Json -Depth 30 -Compress)
}

# Recursively extract dataset references from activities
function Get-ActivityDatasetReferences {
    param(
        [array]$Activities
    )

    foreach ($Activity in $Activities) {

        foreach ($Direction in @("inputs", "outputs")) {

            $References = $Activity.$Direction

            foreach ($Reference in $References) {

                if ($Reference.referenceName) {

                    [PSCustomObject]@{
                        ActivityName = $Activity.name
                        ActivityType = $Activity.type
                        Direction    = $Direction
                        DatasetName  = $Reference.referenceName
                    }
                }
            }
        }

        # Inspect nested activities
        $TypeProperties = $Activity.typeProperties

        if ($TypeProperties.activities) {
            Get-ActivityDatasetReferences $TypeProperties.activities
        }

        if ($TypeProperties.ifTrueActivities) {
            Get-ActivityDatasetReferences $TypeProperties.ifTrueActivities
        }

        if ($TypeProperties.ifFalseActivities) {
            Get-ActivityDatasetReferences $TypeProperties.ifFalseActivities
        }

        if ($TypeProperties.defaultActivities) {
            Get-ActivityDatasetReferences $TypeProperties.defaultActivities
        }

        foreach ($Case in $TypeProperties.cases) {
            if ($Case.activities) {
                Get-ActivityDatasetReferences $Case.activities
            }
        }
    }
}

# Get pipeline list
Write-Host "Retrieving pipelines..." -ForegroundColor Cyan

$PipelineList = az datafactory pipeline list `
    --resource-group $ResourceGroup `
    --factory-name $FactoryName `
    --output json | ConvertFrom-Json


# $PipelineList = Get-AzDataFactoryV2Pipeline `
#     -ResourceGroupName $ResourceGroup `
#     -DataFactoryName $FactoryName
#     -output json | ConvertFrom-Json

if ($LASTEXITCODE -ne 0) {
    throw "Unable to retrieve pipeline list."
}

$Results = @()

foreach ($Pipeline in $PipelineList) {

    Write-Host "Processing pipeline: $($Pipeline.name)"

    # Get complete pipeline definition
    $PipelineDefinition = az datafactory pipeline show `
        --resource-group $ResourceGroup `
        --factory-name $FactoryName `
        --name $Pipeline.name `
        --output json | ConvertFrom-Json

    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Unable to retrieve $($Pipeline.name)"
        continue
    }

    $Activities = $PipelineDefinition.properties.activities

    $DatasetReferences = @(
        Get-ActivityDatasetReferences -Activities $Activities
    )

    if ($DatasetReferences.Count -eq 0) {
        $Results += [PSCustomObject]@{
            PipelineName = $Pipeline.name
            ActivityName = ""
            ActivityType = ""
            Direction    = ""
            DatasetName  = ""
            DatasetType  = ""
            LinkedService = ""
            SchemaName   = ""
            TableName    = ""
            Query        = ""
        }
        continue
    }

    foreach ($Reference in $DatasetReferences) {

        # Get dataset definition
        $Dataset = az datafactory dataset show `
            --resource-group $ResourceGroup `
            --factory-name $FactoryName `
            --name $Reference.DatasetName `
            --output json | ConvertFrom-Json

        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Dataset not found: $($Reference.DatasetName)"
            continue
        }

        $Properties = $Dataset.properties
        $TypeProps = $Properties.typeProperties

        # Extract dataset information
        $LinkedService = $Properties.linkedServiceName.referenceName

        $Schema = Format-Value $TypeProps.schema

        $Table = Format-Value $TypeProps.tableName

        if (-not $Table) {
            $Table = Format-Value $TypeProps.table
        }

        $Query = Format-Value $TypeProps.sqlReaderQuery

        if (-not $Query) {
            $Query = Format-Value $TypeProps.query
        }

        $Results += [PSCustomObject]@{
            PipelineName  = $Pipeline.name
            ActivityName  = $Reference.ActivityName
            ActivityType  = $Reference.ActivityType
            Direction     = $Reference.Direction
            DatasetName   = $Reference.DatasetName
            DatasetType   = $Properties.type
            LinkedService = $LinkedService
            SchemaName    = $Schema
            TableName     = $Table
            Query         = $Query
        }
    }
}

# Export results
$Results |
    Export-Csv -Path $OutputCsv -NoTypeInformation -Encoding UTF8

Write-Host ""
Write-Host "Inventory completed successfully!" -ForegroundColor Green
Write-Host "Total records: $($Results.Count)"
Write-Host "Output file: $OutputCsv"
