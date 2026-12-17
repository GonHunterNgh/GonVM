<#
.SYNOPSIS
    GON VM - Safe Windows 11 ARM64 VM Cleaner & Debloater (SEB-safe, .NET/WebView2-safe).
.DESCRIPTION
    Reduces RAM/CPU overhead and prevents virtual disk bloat on Apple Silicon VMs without
    stripping WinSxS, Windows Defender, WebView2, or .NET components needed by Safe Exam Browser (SEB).
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\clean-win11-arm.ps1
    powershell -ExecutionPolicy Bypass -File .\clean-win11-arm.ps1 -CleanupWinSxS
#>
[CmdletBinding()]
param(
    [switch]$CleanupWinSxS
)

$ErrorActionPreference = 'Continue'

$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    Write-Error 'Please run this script in an Administrator PowerShell window.'
    exit 1
}

function Set-RegistryValue {
    param(
        [string]$Path,
        [string]$Name,
        [object]$Value,
        [string]$Type = 'DWord'
    )
    if (-not (Test-Path $Path)) {
        New-Item -Path $Path -Force -ErrorAction SilentlyContinue | Out-Null
    }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction SilentlyContinue | Out-Null
}

function Invoke-ForAllUserHives {
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Action
    )
    & $Action 'HKCU:'

    Get-ChildItem 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '^S-1-5-21-' -and $_.PSChildName -notlike '*_Classes' } |
        ForEach-Object { & $Action "Registry::HKEY_USERS\$($_.PSChildName)" }

    $ntuserFiles = @()
    $ntuserFiles += Get-ChildItem 'C:\Users' -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin @('Public', 'All Users', 'Default User') } |
        ForEach-Object { Join-Path $_.FullName 'NTUSER.DAT' }
    foreach ($ntuser in ($ntuserFiles | Select-Object -Unique)) {
        if (-not (Test-Path $ntuser)) { continue }
        $tempHive = 'HKU\GonCleanTemp'
        & reg.exe load $tempHive $ntuser *> $null
        if ($LASTEXITCODE -eq 0) {
            try {
                & $Action 'Registry::HKEY_USERS\GonCleanTemp'
            } finally {
                [GC]::Collect()
                [GC]::WaitForPendingFinalizers()
                Start-Sleep -Milliseconds 150
                & reg.exe unload $tempHive *> $null
            }
        }
    }
}

Write-Host '[1/6] Disabling Hibernation & adding Defender exclusion for GON VM Guest Agent...' -ForegroundColor Cyan
powercfg /h off | Out-Null
Add-MpPreference -ExclusionPath 'C:\Program Files\OSMates' -ErrorAction SilentlyContinue

Write-Host '[2/6] Disabling Telemetry, Widgets, Copilot, Bing Start Search, Consumer Bloat & GameDVR...' -ForegroundColor Cyan
# Machine-wide policies (stops auto-reinstall of sponsored Store apps)
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableSoftLanding' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0

# Per-user tweaks applied across HKCU, loaded user SIDs, unloaded user profiles, and Default User
Invoke-ForAllUserHives {
    param([string]$Root)
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" 'SubscribedContent-338388Enabled' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" 'SubscribedContent-338389Enabled' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" 'SubscribedContent-353694Enabled' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" 'SubscribedContent-353696Enabled' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" 'SilentInstalledAppsEnabled' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'TaskbarDa' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'ShowCopilotButton' 0
    Set-RegistryValue "$Root\Software\Policies\Microsoft\Windows\WindowsCopilot" 'TurnOffWindowsCopilot' 1
    Set-RegistryValue "$Root\Software\Policies\Microsoft\Windows\Explorer" 'DisableSearchBoxSuggestions' 1
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\Search" 'BingSearchEnabled' 0
    Set-RegistryValue "$Root\System\GameConfigStore" 'GameDVR_Enabled' 0
    Set-RegistryValue "$Root\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" 'GlobalUserDisabled' 1
}

Write-Host '[3/6] Removing non-essential preinstalled bloatware (keeping Store, winget, WebView2, Defender)...' -ForegroundColor Cyan
$bloatPatterns = @(
    'Clipchamp.Clipchamp',
    'Microsoft.BingNews',
    'Microsoft.BingWeather',
    'Microsoft.BingSearch',
    'Microsoft.GamingApp',
    'Microsoft.GetHelp',
    'Microsoft.Getstarted',
    'Microsoft.MicrosoftOfficeHub',
    'Microsoft.MicrosoftSolitaireCollection',
    'Microsoft.OutlookForWindows',
    'Microsoft.People',
    'Microsoft.PowerAutomateDesktop',
    'Microsoft.Todos',
    'Microsoft.WindowsFeedbackHub',
    'Microsoft.WindowsMaps',
    'Microsoft.YourPhone',
    'Microsoft.Xbox.TCUI',
    'Microsoft.XboxGameOverlay',
    'Microsoft.XboxGamingOverlay',
    'Microsoft.XboxIdentityProvider',
    'Microsoft.XboxSpeechToTextOverlay',
    'Microsoft.ZuneMusic',
    'Microsoft.ZuneVideo',
    'MicrosoftCorporationII.QuickAssist',
    'MSTeams'
)
$provisioned = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
foreach ($pattern in $bloatPatterns) {
    Get-AppxPackage -AllUsers -Name $pattern -ErrorAction SilentlyContinue | Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue
    if ($provisioned) {
        $provisioned |
            Where-Object { $_.DisplayName -eq $pattern } |
            Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Out-Null
    }
}

Write-Host '[4/6] Stopping OneDrive auto-start and VM disk thrashing (SysMain/DiagTrack)...' -ForegroundColor Cyan
Invoke-ForAllUserHives {
    param([string]$Root)
    Remove-ItemProperty -Path "$Root\Software\Microsoft\Windows\CurrentVersion\Run" -Name 'OneDrive' -ErrorAction SilentlyContinue
}
foreach ($svc in @('SysMain', 'DiagTrack', 'dmwappushservice')) {
    if (Get-Service -Name $svc -ErrorAction SilentlyContinue) {
        Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue
    }
}

Write-Host '[5/6] Clearing temporary caches and Delivery Optimization files...' -ForegroundColor Cyan
Remove-Item -Path "$env:TEMP\*" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path 'C:\Windows\Temp\*' -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem 'C:\Users' -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $userTemp = Join-Path $_.FullName 'AppData\Local\Temp'
    if (Test-Path $userTemp) {
        Remove-Item -Path "$userTemp\*" -Recurse -Force -ErrorAction SilentlyContinue
    }
}
Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue

if ($CleanupWinSxS) {
    Write-Host '[6/6] Running DISM WinSxS component cleanup (takes 1-3 minutes)...' -ForegroundColor Cyan
    Dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase
} else {
    Write-Host '[6/6] Skipping DISM WinSxS cleanup (pass -CleanupWinSxS to shrink C:\Windows\WinSxS too).' -ForegroundColor DarkGray
}

Write-Host ''
Write-Host 'Done! Shut down Windows and run: gonvm vm compact "<vm-name>" on macOS to reclaim freed APFS space.' -ForegroundColor Green
