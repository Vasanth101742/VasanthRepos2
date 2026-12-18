
# ================================================================
# AZURE DATA FACTORY - COMPLETE INVENTORY
#
# Authentication : Azure CLI
# Extraction     : Azure Management REST API
# PowerShell     : Windows PowerShell 5.1+
# Az Modules     : Not required
#
# Scope          : All ADF factories in selected subscription
# Output         : Consolidated CSV
# ================================================================

$ErrorActionPreference = "Stop"

# ---------------- CONFIGURATION ----------------

$SubscriptionId = "c43799dd-16d5-4cda-bbe8-40d96687835e"
$ResourceGroup = "ELGI-datawh"
$FactoryName   = "ELGI-ADF"


$OutputFolder = "C:\ADF_Inventory"

$ApiVersion = "2018-06-01"
$ResourceApiVersion = "2021-04-01"

$OutputFile = Join-Path $OutputFolder "ADF_Complete_Inventory.csv"
$ErrorFile = Join-Path $OutputFolder "ADF_Inventory_Errors.log"

New-Item -ItemType Directory -Path $OutputFolder -Force |
    Out-Null

if (Test-Path $ErrorFile) {
    Remove-Item $ErrorFile -Force
}

# ---------------- LOGGING ----------------

function Write-Log {
    param(
        [string]$Message,
        [string]$Level = "INFO"
    )

    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [$Level] $Message"

    Write-Host $line

    if ($Level -eq "ERROR" -or $Level -eq "WARNING") {
        Add-Content -Path $ErrorFile -Value $line
    }
}

# ---------------- PROPERTY ACCESS ----------------

function Get-PropertyValue {
    param(
        $Object,
        [string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }

    $property = $Object.PSObject.Properties[$Name]

    if ($property) {
        return $property.Value
    }

    return $null
}

function Get-TextValue {
    param($Value)

    if ($null -eq $Value) {
        return ""
    }

    if ($Value -is [string]) {
        return $Value
    }

    if ($Value -is [PSCustomObject]) {

        $inner = Get-PropertyValue $Value "value"

        if ($null -ne $inner) {
            return [string]$inner
        }

        return ConvertTo-Json -InputObject $Value -Depth 20 -Compress
    }

    return [string]$Value
}

# ---------------- AZURE CLI VALIDATION ----------------

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw "Azure CLI not found. Install Azure CLI first."
}

# $azVersion = az --version 2>&1

# if ($LASTEXITCODE -ne 0) {
#     throw "Unable to execute Azure CLI."
# }

# Validate Azure CLI installation without checking online updates

$azVersion = az version --output json 2>$null

if ($LASTEXITCODE -ne 0) {
    throw "Azure CLI is not working. Please verify installation."
}

Write-Host "Azure CLI is available." -ForegroundColor Green


if (-not $SubscriptionId) {

    $SubscriptionId = (
        az account show --query id -o tsv
    ).Trim()

    if ($LASTEXITCODE -ne 0 -or -not $SubscriptionId) {
        throw "Please run az login before executing this script."
    }
}
else {

    az account set --subscription $SubscriptionId

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to select subscription $SubscriptionId"
    }
}

Write-Log "Using subscription $SubscriptionId"

# ---------------- REST API FUNCTION ----------------

function Invoke-AzureRest {

    param(
        [Parameter(Mandatory)]
        [string]$Url
    )

    $result = & az rest `
        --method GET `
        --url $Url `
        --output json `
        --only-show-errors 2>&1

    if ($LASTEXITCODE -ne 0) {
        throw "REST API failed: $($result -join ' ')"
    }

    $json = $result -join "`n"

    if ([string]::IsNullOrWhiteSpace($json)) {
        return $null
    }

    try {
        return ($json | ConvertFrom-Json)
    }
    catch {
        throw "Unable to parse REST API JSON response: $_"
    }
}

# ---------------- PAGINATION ----------------


function Get-RestCollection {

    param(
        [Parameter(Mandatory = $true)]
        [string]$Url
    )

    $AllItems = @()
    $NextUrl = $Url

    while (-not [string]::IsNullOrWhiteSpace($NextUrl)) {

        Write-Log "Retrieving: $NextUrl" "INFO"

        # Get Azure management access token
        $AccessToken = az account get-access-token `
            --resource "https://management.azure.com/" `
            --query accessToken `
            --output tsv

        if ($LASTEXITCODE -ne 0 -or
            [string]::IsNullOrWhiteSpace($AccessToken)) {

            throw "Unable to obtain Azure Management access token."
        }

        $Headers = @{
            Authorization = "Bearer $($AccessToken.Trim())"
            Accept        = "application/json"
        }

        try {

            # Invoke-RestMethod handles the URL directly.
            # No CMD shell interpretation of $skipToken.
            $Response = Invoke-RestMethod `
                -Uri $NextUrl `
                -Method GET `
                -Headers $Headers `
                -ErrorAction Stop

            if ($Response.value) {
                $AllItems += @($Response.value)
            }

            # Preserve the original nextLink URL.
            # Do NOT replace %24 with $.
            $NextUrl = [string]$Response.nextLink

        }
        catch {

            throw "Azure REST pagination failed. URL: $NextUrl. Error: $($_.Exception.Message)"
        }
    }

    return ,$AllItems
}



# ---------------- SECRET FILTER ----------------

function Remove-SensitiveProperties {

    param($Object)

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [PSCustomObject]) {

        $clean = [ordered]@{}

        foreach ($property in $Object.PSObject.Properties) {

            if ($property.Name -match
                'password|secret|token|accountKey|sasToken|clientSecret|privateKey|connectionString|authorization|credential') {

                $clean[$property.Name] = "[REDACTED]"
            }
            else {

                $clean[$property.Name] =
                    Remove-SensitiveProperties $property.Value
            }
        }

        return [PSCustomObject]$clean
    }

    if ($Object -is [System.Array]) {

        $cleanArray = @()

        foreach ($item in $Object) {
            $cleanArray += ,(Remove-SensitiveProperties $item)
        }

        return ,$cleanArray
    }

    return $Object
}

function Convert-SafeJson {

    param($Object)

    if ($null -eq $Object) {
        return ""
    }

    $safeObject = Remove-SensitiveProperties $Object

    return ConvertTo-Json -InputObject $safeObject -Depth 50 -Compress
}

# ---------------- RECURSIVE ACTIVITY EXTRACTION ----------------

function Get-PipelineActivities {

    param(
        [array]$Activities,
        [string]$ParentActivity = ""
    )

    $result = @()

    foreach ($activity in $Activities) {

        $result += [PSCustomObject]@{
            Activity = $activity
            Parent = $ParentActivity
        }

        $tp = $activity.typeProperties

        if ($null -eq $tp) {
            continue
        }

        # ForEach, Until and other nested activity containers
        if ($tp.activities) {

            $result += Get-PipelineActivities `
                -Activities $tp.activities `
                -ParentActivity $activity.name
        }

        # If Condition
        foreach ($branch in @(
            $tp.ifTrueActivities,
            $tp.ifFalseActivities
        )) {

            if ($branch) {

                $result += Get-PipelineActivities `
                    -Activities $branch `
                    -ParentActivity $activity.name
            }
        }

        # Switch
        foreach ($case in @($tp.cases)) {

            if ($case.activities) {

                $result += Get-PipelineActivities `
                    -Activities $case.activities `
                    -ParentActivity $activity.name
            }
        }

        # Switch default branch
        if ($tp.defaultActivities) {

            $result += Get-PipelineActivities `
                -Activities $tp.defaultActivities `
                -ParentActivity $activity.name
        }
    }

    return $result
}

# ---------------- RECURSIVE PROPERTY SCAN ----------------

function Find-PropertyValues {

    param(
        $Object,
        [string]$Pattern
    )

    $found = @()

    if ($null -eq $Object) {
        return @()
    }

    if ($Object -is [PSCustomObject]) {

        foreach ($property in $Object.PSObject.Properties) {

            if ($property.Name -match $Pattern) {

                if ($property.Value -is [string] -or
                    $property.Value -is [ValueType]) {

                    $found += "$($property.Name)=$($property.Value)"
                }
            }

            $found += Find-PropertyValues `
                -Object $property.Value `
                -Pattern $Pattern
        }
    }
    elseif ($Object -is [System.Array]) {

        foreach ($item in $Object) {

            $found += Find-PropertyValues `
                -Object $item `
                -Pattern $Pattern
        }
    }

    return @($found | Select-Object -Unique)
}

# ---------------- DYNAMIC EXPRESSION EXTRACTION ----------------

function Get-Expressions {

    param(
        $Object,
        [string]$Path = ""
    )

    $found = @()

    if ($null -eq $Object) {
        return @()
    }

    if ($Object -is [PSCustomObject]) {

        $expressionType = Get-PropertyValue $Object "type"
        $expressionValue = Get-PropertyValue $Object "value"

        if ($expressionType -eq "Expression" -and $expressionValue) {
            $found += "$Path=$expressionValue"
        }

        foreach ($property in $Object.PSObject.Properties) {

            $currentPath = "$Path.$($property.Name)"

            if ($property.Value -is [string] -and
                $property.Value -match '^\s*@') {

                $found += "$currentPath=$($property.Value)"
            }

            $found += Get-Expressions `
                -Object $property.Value `
                -Path $currentPath
        }
    }
    elseif ($Object -is [System.Array]) {

        for ($i = 0; $i -lt $Object.Count; $i++) {

            $found += Get-Expressions `
                -Object $Object[$i] `
                -Path "$Path[$i]"
        }
    }

    return @($found | Select-Object -Unique)
}

# ---------------- SQL AND PROCEDURE EXTRACTION ----------------

function Get-SqlDetails {

    param($Object)

    $queries = @()
    $procedures = @()

    if ($null -eq $Object) {
        return @{
            Query = ""
            Procedure = ""
        }
    }

    if ($Object -is [PSCustomObject]) {

        foreach ($property in $Object.PSObject.Properties) {

            $name = $property.Name
            $value = $property.Value

            if ($value -is [string]) {

                if ($name -match
                    'sqlReaderQuery|query|scriptBlock|sqlQuery|commandText') {

                    $queries += "$name=$value"
                }

                if ($name -match
                    'storedProcedureName|procedureName') {

                    $procedures += "$name=$value"
                }
            }

            $child = Get-SqlDetails $value

            $queries += $child.Query
            $procedures += $child.Procedure
        }
    }
    elseif ($Object -is [System.Array]) {

        foreach ($item in $Object) {

            $child = Get-SqlDetails $item

            $queries += $child.Query
            $procedures += $child.Procedure
        }
    }

    return @{
        Query = (($queries | Select-Object -Unique) -join " | ")
        Procedure = (($procedures | Select-Object -Unique) -join " | ")
    }
}

# ---------------- DATASET METADATA ----------------

function Get-DatasetMetadata {

    param(
        $Dataset,
        $LinkedService
    )

    $tp = $Dataset.properties.typeProperties
    $ls = $null

    if ($LinkedService) {
        $ls = $LinkedService.properties.typeProperties
    }

    $server = ""
    $database = ""
    $schema = ""
    $table = ""

    foreach ($object in @($ls, $tp)) {

        if ($null -eq $object) {
            continue
        }

        foreach ($key in @("serverName", "host", "server")) {

            $value = Get-PropertyValue $object $key

            if ($value) {
                $server = Get-TextValue $value
                break
            }
        }

        foreach ($key in @("databaseName", "database")) {

            $value = Get-PropertyValue $object $key

            if ($value) {
                $database = Get-TextValue $value
                break
            }
        }

        foreach ($key in @("schema", "schemaName")) {

            $value = Get-PropertyValue $object $key

            if ($value) {
                $schema = Get-TextValue $value
                break
            }
        }

        foreach ($key in @("tableName", "table")) {

            $value = Get-PropertyValue $object $key

            if ($value) {
                $table = Get-TextValue $value
                break
            }
        }
    }

    return @{
        Server = $server
        Database = $database
        Schema = $schema
        Table = $table
    }
}

# ---------------- FACTORY DISCOVERY ----------------

Write-Log "Discovering Data Factories"

$factoryUrl = "https://management.azure.com/subscriptions/$SubscriptionId/resources?api-version=$ResourceApiVersion"

$allResources = Get-RestCollection -Url $factoryUrl

$factories = @(
    $allResources |
        Where-Object {
            $_.type -eq "Microsoft.DataFactory/factories"
        }
)

Write-Log "Factories found: $($factories.Count)"

$inventory = [System.Collections.Generic.List[object]]::new()

# ---------------- PROCESS FACTORIES ----------------

foreach ($factory in $factories) {

    $factoryName = $factory.name
    $resourceGroup = $factory.id.Split('/')[4]
    $factoryLocation = $factory.location

    Write-Log "Processing Factory: $factoryName"

    $baseUrl = "https://management.azure.com$($factory.id)"

    try {

        # Retrieve factory resources
        $pipelines = Get-RestCollection `
            "$baseUrl/pipelines?api-version=$ApiVersion"

        $datasets = Get-RestCollection `
            "$baseUrl/datasets?api-version=$ApiVersion"

        $linkedServices = Get-RestCollection `
            "$baseUrl/linkedservices?api-version=$ApiVersion"

        $triggers = Get-RestCollection `
            "$baseUrl/triggers?api-version=$ApiVersion"

        $integrationRuntimes = Get-RestCollection `
            "$baseUrl/integrationruntimes?api-version=$ApiVersion"

        # Create lookup tables
        $datasetLookup = @{}
        $linkedLookup = @{}

        foreach ($ds in $datasets) {
            $datasetLookup[$ds.name] = $ds
        }

        foreach ($ls in $linkedServices) {
            $linkedLookup[$ls.name] = $ls
        }

        # Trigger associations
        $triggerLookup = @{}

        foreach ($trigger in $triggers) {

            foreach ($association in @(
                $trigger.properties.pipelines
            )) {

                if ($association.pipelineReference.referenceName) {

                    $pipelineRef = $association.pipelineReference.referenceName

                    if (-not $triggerLookup.ContainsKey($pipelineRef)) {
                        $triggerLookup[$pipelineRef] = @()
                    }

                    $triggerLookup[$pipelineRef] += $trigger.name
                }
            }
        }

        Write-Log "Pipelines: $($pipelines.Count), Datasets: $($datasets.Count), Linked Services: $($linkedServices.Count)"

        # Process each pipeline
        foreach ($pipeline in $pipelines) {

            $pipelineName = $pipeline.name

            Write-Log "Processing Pipeline: $pipelineName"

            $pipelineParameters = Convert-SafeJson `
                $pipeline.properties.parameters

            $pipelineTriggers = ""

            if ($triggerLookup.ContainsKey($pipelineName)) {
                $pipelineTriggers = $triggerLookup[$pipelineName] -join ";"
            }

            $activities = @(
                Get-PipelineActivities `
                    -Activities $pipeline.properties.activities
            )

            # Include an empty activity row for pipelines without activities
            if ($activities.Count -eq 0) {

                $activities = @(
                    [PSCustomObject]@{
                        Activity = [PSCustomObject]@{
                            name = ""
                            type = ""
                            typeProperties = $null
                            inputs = @()
                            outputs = @()
                            dependsOn = @()
                        }
                        Parent = ""
                    }
                )
            }

            foreach ($entry in $activities) {

                $activity = $entry.Activity
                $tp = $activity.typeProperties

                $inputs = @($activity.inputs)
                $outputs = @($activity.outputs)

                if ($inputs.Count -eq 0) {
                    $inputs = @($null)
                }

                if ($outputs.Count -eq 0) {
                    $outputs = @($null)
                }

                $sql = Get-SqlDetails $activity

                $expressions = @(
                    Get-Expressions $activity
                )

                $dependency = @(
                    $activity.dependsOn |
                        ForEach-Object {
                            $_.activity
                        }
                ) -join ";"

                $childPipeline = ""

                if ($tp.pipeline.referenceName) {
                    $childPipeline = $tp.pipeline.referenceName
                }

                # Integration runtime references
                $runtimeNames = @(
                    Find-PropertyValues `
                        -Object $activity `
                        -Pattern '^referenceName$'
                )

                # Process all input/output combinations
                foreach ($input in $inputs) {

                    foreach ($output in $outputs) {

                        $sourceName = ""
                        $destinationName = ""

                        $source = @{
                            LinkedService = ""
                            Server = ""
                            Database = ""
                            Schema = ""
                            Table = ""
                            LinkedServiceType = ""
                        }

                        $destination = @{
                            LinkedService = ""
                            Server = ""
                            Database = ""
                            Schema = ""
                            Table = ""
                            LinkedServiceType = ""
                        }

                        # Source dataset
                        if ($input) {

                            $sourceName = $input.referenceName

                            if ($datasetLookup.ContainsKey($sourceName)) {

                                $ds = $datasetLookup[$sourceName]

                                $lsName = $ds.properties.linkedServiceName.referenceName

                                $source.LinkedService = $lsName

                                $lsObject = $null

                                if ($linkedLookup.ContainsKey($lsName)) {
                                    $lsObject = $linkedLookup[$lsName]
                                    $source.LinkedServiceType = $lsObject.properties.type
                                }

                                $meta = Get-DatasetMetadata $ds $lsObject

                                $source.Server = $meta.Server
                                $source.Database = $meta.Database
                                $source.Schema = $meta.Schema
                                $source.Table = $meta.Table
                            }
                        }

                        # Destination dataset
                        if ($output) {

                            $destinationName = $output.referenceName

                            if ($datasetLookup.ContainsKey($destinationName)) {

                                $ds = $datasetLookup[$destinationName]

                                $lsName = $ds.properties.linkedServiceName.referenceName

                                $destination.LinkedService = $lsName

                                $lsObject = $null

                                if ($linkedLookup.ContainsKey($lsName)) {
                                    $lsObject = $linkedLookup[$lsName]
                                    $destination.LinkedServiceType = $lsObject.properties.type
                                }

                                $meta = Get-DatasetMetadata $ds $lsObject

                                $destination.Server = $meta.Server
                                $destination.Database = $meta.Database
                                $destination.Schema = $meta.Schema
                                $destination.Table = $meta.Table
                            }
                        }

                        $row = [PSCustomObject]@{

                            # SubscriptionId = $SubscriptionId
                            # ResourceGroup = $resourceGroup
                            # FactoryName = $factoryName
                            # FactoryLocation = $factoryLocation

                            PipelineName = $pipelineName
                            # PipelineDescription = $pipeline.properties.description
                            # PipelineParameters = $pipelineParameters
                            # TriggerNames = $pipelineTriggers

                            ActivityName = $activity.name
                            ParentActivity = $entry.Parent
                            ActivityType = $activity.type

                            SourceDataset = $sourceName
                            SourceLinkedService = $source.LinkedService
                            SourceLinkedServiceType = $source.LinkedServiceType
                            SourceServer = $source.Server
                            SourceDatabase = $source.Database
                            SourceSchema = $source.Schema
                            SourceTable = $source.Table

                            DestinationDataset = $destinationName
                            DestinationLinkedService = $destination.LinkedService
                            DestinationLinkedServiceType = $destination.LinkedServiceType
                            DestinationServer = $destination.Server
                            DestinationDatabase = $destination.Database
                            DestinationSchema = $destination.Schema
                            DestinationTable = $destination.Table

                            # SQLQuery = $sql.Query
                            # StoredProcedure = $sql.Procedure

                            # DynamicExpressions = (
                            #     $expressions -join " | "
                            # )

                            # DependsOn = $dependency
                            # ChildPipeline = $childPipeline

                            # ActivityDefinition = Convert-SafeJson $activity
                        }

                        $inventory.Add($row)
                    }
                }
            }
        }

    }
    catch {

        Write-Log "Factory failed: $factoryName. $_" "ERROR"
        continue
    }
}

# ---------------- EXPORT INVENTORY ----------------

if ($inventory.Count -gt 0) {

    $inventory |
        Export-Csv `
            -Path $OutputFile `
            -NoTypeInformation `
            -Encoding UTF8

    Write-Log "Inventory export completed."

    Write-Host ""
    Write-Host "============================================"
    Write-Host "ADF INVENTORY COMPLETED"
    Write-Host "============================================"
    Write-Host "Subscription : $SubscriptionId"
    Write-Host "Factories    : $($factories.Count)"
    Write-Host "Rows         : $($inventory.Count)"
    Write-Host "Output       : $OutputFile"
    Write-Host "Errors       : $ErrorFile"

}
else {

    Write-Log "No pipeline activity records were extracted." "WARNING"
}

Write-Host ""
Write-Host "Inventory processing finished."
