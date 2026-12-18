
# =====================================================
# COMPLETE WINDOWS SYSTEM INVENTORY
# =====================================================

$OutputFolder = "$env:USERPROFILE\Desktop\SystemInventory"

New-Item -ItemType Directory -Path $OutputFolder -Force |
    Out-Null

$ComputerName = $env:COMPUTERNAME
$DateStamp = Get-Date -Format "yyyyMMdd_HHmmss"

Write-Host "Collecting system inventory..." -ForegroundColor Green

# -----------------------------------------------------
# 1. SYSTEM CONFIGURATION
# -----------------------------------------------------

$OS = Get-CimInstance Win32_OperatingSystem
$Computer = Get-CimInstance Win32_ComputerSystem
$CPU = Get-CimInstance Win32_Processor
$BIOS = Get-CimInstance Win32_BIOS

$SystemInfo = [PSCustomObject]@{

    ComputerName = $ComputerName

    Manufacturer = $Computer.Manufacturer
    Model = $Computer.Model

    OperatingSystem = $OS.Caption
    OSVersion = $OS.Version
    BuildNumber = $OS.BuildNumber
    Architecture = $OS.OSArchitecture

    Processor = ($CPU.Name -join "; ")
    CPUCores = ($CPU.NumberOfCores | Measure-Object -Sum).Sum
    LogicalProcessors = ($CPU.NumberOfLogicalProcessors | Measure-Object -Sum).Sum

    TotalRAM_GB = [math]::Round(
        $Computer.TotalPhysicalMemory / 1GB, 2
    )

    BIOSVersion = $BIOS.SMBIOSBIOSVersion
    BIOSSerialNumber = $BIOS.SerialNumber

    WindowsInstallDate = $OS.InstallDate
    LastBootTime = $OS.LastBootUpTime

    InventoryDate = Get-Date
}

$SystemInfo | Export-Csv `
    "$OutputFolder\SystemConfiguration_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 2. RUNNING PROCESSES / APPLICATIONS
# -----------------------------------------------------

$Processes = Get-Process | Select-Object `
    @{N='ComputerName';E={$ComputerName}},
    ProcessName,
    Id,
    MainWindowTitle,
    @{N='Memory_MB';E={
        [math]::Round($_.WorkingSet64 / 1MB, 2)
    }},
    @{N='CPU_Seconds';E={
        if ($null -ne $_.CPU) {
            [math]::Round($_.CPU, 2)
        } else {
            0
        }
    }},
    StartTime

$Processes | Export-Csv `
    "$OutputFolder\RunningApplications_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 3. INSTALLED APPLICATIONS
# -----------------------------------------------------

$RegistryPaths = @(
    "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
    "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
    "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
)

$Applications = Get-ItemProperty `
    $RegistryPaths -ErrorAction SilentlyContinue |
    Where-Object {$_.DisplayName} |
    Select-Object `
        @{N='ComputerName';E={$ComputerName}},
        DisplayName,
        DisplayVersion,
        Publisher,
        InstallDate,
        InstallLocation

$Applications |
    Sort-Object DisplayName -Unique |
    Export-Csv `
        "$OutputFolder\InstalledApplications_$DateStamp.csv" `
        -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 4. PHYSICAL DISKS
# -----------------------------------------------------

$Disks = Get-CimInstance Win32_DiskDrive |
    Select-Object Model,
        Manufacturer,
        InterfaceType,
        MediaType,
        @{N='Size_GB';E={
            [math]::Round($_.Size / 1GB, 2)
        }},
        SerialNumber

$Disks | Export-Csv `
    "$OutputFolder\PhysicalDisks_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 5. LOGICAL DISKS
# -----------------------------------------------------

$LogicalDisks = Get-CimInstance Win32_LogicalDisk |
    Where-Object {$_.DriveType -eq 3} |
    Select-Object DeviceID,
        VolumeName,
        FileSystem,
        @{N='TotalSize_GB';E={
            [math]::Round($_.Size / 1GB, 2)
        }},
        @{N='FreeSpace_GB';E={
            [math]::Round($_.FreeSpace / 1GB, 2)
        }},
        @{N='UsedSpace_GB';E={
            [math]::Round(($_.Size - $_.FreeSpace) / 1GB, 2)
        }}

$LogicalDisks | Export-Csv `
    "$OutputFolder\LogicalDisks_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 6. NETWORK ADAPTERS
# -----------------------------------------------------

$Network = Get-NetAdapter |
    Select-Object Name,
        InterfaceDescription,
        Status,
        MacAddress,
        LinkSpeed

$Network | Export-Csv `
    "$OutputFolder\NetworkAdapters_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 7. IP CONFIGURATION
# -----------------------------------------------------

$IPConfig = Get-NetIPConfiguration |
    Select-Object InterfaceAlias,
        InterfaceIndex,
        IPv4Address,
        IPv6Address,
        IPv4DefaultGateway,
        DNSServer

$IPConfig | Export-Csv `
    "$OutputFolder\IPConfiguration_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# 8. GRAPHICS CARD
# -----------------------------------------------------

$Graphics = Get-CimInstance Win32_VideoController |
    Select-Object Name,
        DriverVersion,
        VideoProcessor,
        @{N='AdapterRAM_MB';E={
            if ($_.AdapterRAM) {
                [math]::Round($_.AdapterRAM / 1MB, 2)
            }
        }},
        CurrentHorizontalResolution,
        CurrentVerticalResolution

$Graphics | Export-Csv `
    "$OutputFolder\Graphics_$DateStamp.csv" `
    -NoTypeInformation -Encoding UTF8

# -----------------------------------------------------
# COMPLETION
# -----------------------------------------------------

Write-Host ""
Write-Host "========================================"
Write-Host "SYSTEM INVENTORY COMPLETED"
Write-Host "========================================"

Write-Host "Computer Name       : $ComputerName"
Write-Host "Installed Apps      : $($Applications.Count)"
Write-Host "Running Processes   : $($Processes.Count)"
Write-Host "Physical Disks      : $($Disks.Count)"
Write-Host "Logical Disks       : $($LogicalDisks.Count)"
Write-Host "Output Folder       : $OutputFolder"

Write-Host "========================================"
