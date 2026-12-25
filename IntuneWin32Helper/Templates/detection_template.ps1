<#
.SYNOPSIS
	App detection script
					 
.DESCRIPTION
	This script detects if an app is installed.
					 
.NOTES
	Version:        3.2
	LastMod Date:   2026-12-25
	Purpose/Change: Initial version for detection of specific app versions
    by AZ - https://blog.zarenko.net based on a script by thomas.froitzheim@iteracon.de
#>

Param
  (
    [parameter(Mandatory=$false)]
    [String[]]
    $param
  )

$Action = "Detect"
$PackageID = "#DN#"
# Suchname in der Programmliste (Apps.csv "ArpName", leer = DisplayName).
# Dieselbe Regel wie die Deinstallation: DisplayName -like "<ArpName>*".
$ArpName = "#ARPNAME#"
$TargetVersion = "#VER#"
$logFile = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs\$($PackageID)-$($TargetVersion)_$Action.log"

function Write-Log {
    param (
        [string]$message,
        [string]$logFilePath=$logfile
    )
    Add-Content -Path $logFilePath -Value "$(Get-Date): $message" -Force
    Write-Output $message
}

function Get-VersionParts {
    # Zerlegt eine Version in Zahlen und Rest. [System.Version] kennt nur 2 bis 4 Zahlen ohne Zusatz: "2025", "v1.0",
    # "1.2.3-beta" oder "19c x64" loesten dort eine Ausnahme aus, und die App galt nie als installiert.
    param([string]$Text)
    $m = [regex]::Match($Text.Trim(), '^[vV]?(\d+(?:[.\-_]\d+)*)(.*)$')
    if (-not $m.Success) { return $null }
    return @{
        Numbers = @([regex]::Matches($m.Groups[1].Value, '\d+') | ForEach-Object { [decimal]$_.Value })
        Rest    = $m.Groups[2].Value.Trim()
    }
}

function Compare-NumberList {
    # -1, 0, 1. Fehlende Stellen zaehlen als 0: 1.2 = 1.2.0.0
    param($Left, $Right)
    for ($i = 0; $i -lt [Math]::Max(@($Left).Count, @($Right).Count); $i++) {
        $l = if ($i -lt @($Left).Count)  { @($Left)[$i] }  else { 0 }
        $r = if ($i -lt @($Right).Count) { @($Right)[$i] } else { 0 }
        if ($l -lt $r) { return -1 }
        if ($l -gt $r) { return 1 }
    }
    return 0
}

function Test-VersionReached {
    # Ob die installierte Version mindestens die geforderte ist. Sind die Zahlen gleich und haben BEIDE einen Zusatz, entscheiden
    # die Zahlen darin ("8.00 Compilation 1 (Patch 11)" gegen "... (Patch 5)"). Ohne Zahl am Anfang zaehlt nur derselbe Text.
    param([string]$Installed, [string]$Target)
    if ($Installed.Trim() -eq $Target.Trim()) { return $true }
    $have = Get-VersionParts -Text $Installed
    $want = Get-VersionParts -Text $Target
    if (-not $have -or -not $want) { return $false }
    $order = Compare-NumberList -Left $have.Numbers -Right $want.Numbers
    if ($order -ne 0 -or -not $have.Rest -or -not $want.Rest) { return ($order -ge 0) }
    $haveRest = @([regex]::Matches($have.Rest, '\d+') | ForEach-Object { [decimal]$_.Value })
    $wantRest = @([regex]::Matches($want.Rest, '\d+') | ForEach-Object { [decimal]$_.Value })
    return ((Compare-NumberList -Left $haveRest -Right $wantRest) -ge 0)
}

Function Test-AppInstallation {
    param (
        [string]$AppName,
        [string]$TargetVersion
    )

    $searchPattern = $AppName + "*"
    # Kein HKCU: das Tool installiert immer als SYSTEM (-InstallExperience
    # "system"), die Erkennung laeuft ebenso. HKCU ist dann die Registry von
    # SYSTEM - eine App, die versehentlich ins SYSTEM-Profil installiert wurde,
    # galt als "installiert", obwohl der Benutzer sie nicht hat (Feld
    # 2026-09-28, Greenshot).
    $registryPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
    )

    Try {
        $applicationData = @()
        foreach ($registryPath in $registryPaths) {
            try {
                # Jeder Schluessel einzeln und nur die zwei Werte: ein beschaedigter Eintrag eines anderen Programms liess
                # Get-ItemProperty werfen und verdeckte damit alle uebrigen.
                foreach ($key in @(Get-ChildItem -Path $registryPath -ErrorAction SilentlyContinue)) {
                    try {
                        $entryName = [string]$key.GetValue('DisplayName')
                        if ($entryName -like $searchPattern) {
                            $applicationData += New-Object PSObject -Property @{ DisplayName = $entryName; DisplayVersion = [string]$key.GetValue('DisplayVersion') }
                        }
                    }
                    catch { Write-Log "Entry $($key.Name) skipped: $($_.Exception.Message)" }
                }
            } catch {
                continue
            }
        }

        if ($applicationData.Count -eq 0) {
            Write-Log "App $PackageID NOT found!"
            Write-Log "$Action finished." 
            exit 1
        }

        # Ein Eintrag, der genau so heisst, geht vor: "Git" soll nicht an der Version von "GitHub Desktop" gemessen werden.
        # Sonst zaehlt jeder Treffer des Praefixes, nicht nur der erste (die Reihenfolge der Registry ist Zufall).
        $exact = @($applicationData | Where-Object { $_.DisplayName -eq $AppName })
        if ($exact.Count -gt 0) { $applicationData = $exact }
        $reached = $false
        foreach ($entry in $applicationData) {
            $ok = Test-VersionReached -Installed ([string]$entry.DisplayVersion) -Target $TargetVersion
            Write-Log "Entry: $($entry.DisplayName) - $($entry.DisplayVersion) - $(if ($ok) { 'sufficient' } else { 'older or not comparable' })"
            if ($ok) { $reached = $true }
        }
        if ($reached) {
            Write-Log "App $PackageID found! (Exact or newer version found.)"
            Write-Log "$Action finished."
            exit 0
        } else {
            Write-Log "App $PackageID NOT found! (Older version found.)"
            Write-Log "$Action finished."
            exit 1
        }
    } catch {
            Write-Log "App $PackageID NOT found! (Error during detection: $($_.Exception.Message))"
            Write-Log "$Action finished."            
        exit 2
    }
}

Write-Log "------------------------------------"
Write-Log "$Action $PackageID - $TargetVersion"

Test-AppInstallation -AppName $ArpName -TargetVersion $TargetVersion
