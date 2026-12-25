# ============================================================================
#  Vorlagen und Skripte im Paket: Fingerabdruck der Vorlagen, detection.ps1 und deploy.ps1 schreiben und erneuern,
#  Paketordner lesen.
# ============================================================================

function Open-ScriptForEditing {
    <#
        Oeffnet ein Skript zum Nachbessern. powershell_ise ist abgekuendigt und
        auf Server Core nicht vorhanden - deshalb erst ISE, sonst Notepad.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    if (Get-Command -Name 'powershell_ise.exe' -ErrorAction SilentlyContinue) {
        Start-Process -FilePath 'powershell_ise.exe' -ArgumentList $Path
        return
    }
    Start-Process -FilePath 'notepad.exe' -ArgumentList $Path
}

function Get-TemplateFingerprint {
    <#
        .SYNOPSIS
        Kurz-Hash ueber die Vorlagen, aus denen ein Paket erzeugt wird.

        .DESCRIPTION
        Wird beim Erstellen in das erzeugte deploy.ps1 gestempelt. Das Inventar
        vergleicht den Stempel gegen den aktuellen Stand und zeigt damit, welches
        Paket aus einer aelteren Vorlage stammt.

        Ohne das ist "veraltet" nicht sichtbar: unveraenderliche Pakete sind gut,
        aber nur wenn man sieht, welche nachgezogen werden sollten.

        Gehasht wird der INHALT, nicht der Zeitstempel - ein Kopieren des Repos
        darf den Fingerprint nicht veraendern.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootDir)

    $templateDir = Join-Path $RootDir 'Templates'
    $names = @('deploy_template.ps1', 'detection_template.ps1', 'detection_template-WinGetApp.ps1') | Sort-Object

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $builder = New-Object System.Text.StringBuilder
        foreach ($name in $names) {
            $path = Join-Path $templateDir $name
            if (-not (Test-Path -LiteralPath $path)) { continue }
            $hash = $sha.ComputeHash([System.IO.File]::ReadAllBytes($path))
            $null = $builder.Append($name).Append(':').Append([BitConverter]::ToString($hash).Replace('-', '')).Append(';')
        }
        if ($builder.Length -eq 0) { return '' }
        $final = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($builder.ToString()))
        return ([BitConverter]::ToString($final).Replace('-', '').Substring(0, 12).ToLowerInvariant())
    }
    finally { $sha.Dispose() }
}

function Test-ToolDeployScript {
    <# Stammt dieses deploy.ps1 aus der Vorlage dieses Werkzeugs? Aeltere Pakete tragen noch keinen Stempel, laden aber functions.ps1 ueber $rootDir. #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $raw = [string](Get-Content -LiteralPath $Path -Raw)
    return ($raw -match '(?m)^#\s*ToolTemplateFingerprint:' -or ($raw -match '\$rootDir' -and $raw -match 'functions\.ps1'))
}

function Get-PackageTemplateFingerprint {
    <#
        Liest den Vorlagen-Stempel aus einem erzeugten deploy.ps1. Leer heisst:
        das Paket stammt aus einer Zeit vor dem Stempel - das ist ein anderer
        Zustand als "veraltet" und wird im Inventar auch anders angezeigt.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$DeployScriptPath)

    if ([string]::IsNullOrWhiteSpace($DeployScriptPath)) { return '' }
    if (-not (Test-Path -LiteralPath $DeployScriptPath)) { return '' }

    $raw = Get-Content -LiteralPath $DeployScriptPath -Raw
    $match = [regex]::Match($raw, '(?m)^#\s*ToolTemplateFingerprint:\s*(\S+)')
    if (-not $match.Success) { return '' }

    $value = $match.Groups[1].Value
    # Der unersetzte Platzhalter ist kein Fingerprint.
    if ($value -eq '#TPLFP#') { return '' }
    return $value
}

function Get-DefinitionFingerprint {
    <#
        Kurz-Hash ueber die Felder einer Definition (Apps.csv-Zeile), die in ein Paket und in die App in Intune
        eingehen. Wird beim Bauen in deploy.ps1 gestempelt (# ToolDefinitionFingerprint:). Das Inventar vergleicht
        ihn mit der Zeile von heute: weicht er ab, wurde die Definition nach dem Bau geaendert und das Paket
        spiegelt sie nicht mehr. Eigene Spalten und die Reihenfolge der Spalten zaehlen nicht.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Record,
        # Tool-Ordner: loest einen relativen DetectionScript-Pfad auf, damit der INHALT des Skripts in den Stempel
        # eingeht (sonst bliebe ein geaendertes Erkennungsskript unbemerkt: "Ready" mit dem alten detection.ps1).
        [Parameter(Mandatory = $true)][string]$RootDir
    )

    $fields = @('DisplayName', 'Version', 'Publisher', 'ProgramID', 'WinGetParams', 'SingleMSI', 'MsiProductCode', 'logoURL',
                'InstallCmd', 'UninstallCmd', 'Interactive', 'Architecture', 'MinimumOS', 'ArpName')
    $builder = New-Object System.Text.StringBuilder
    foreach ($field in $fields) {
        $value = ([string]$Record.$field).Trim()
        # Wahrheitswerte: "true", "TRUE" und "True" sind dieselbe Aussage
        if ($field -in 'SingleMSI', 'Interactive') { $value = $value.ToLowerInvariant() }
        $null = $builder.Append($field).Append('=').Append($value).Append("`n")
    }
    # Nur bei gesetztem DetectionScript: der Stempel jeder bisherigen Definition bleibt so unveraendert (sonst
    # waere jedes vorhandene Paket auf einmal "definition changed").
    $detectionPath = Resolve-DetectionScriptPath -Path ([string]$Record.DetectionScript) -RootDir $RootDir
    if ($detectionPath) {
        $null = $builder.Append('DetectionScript=').Append(([string]$Record.DetectionScript).Trim()).Append("`n")
        $content = 'missing'
        if (Test-Path -LiteralPath $detectionPath -PathType Leaf) {
            $contentHash = [System.Security.Cryptography.SHA256]::Create()
            try { $content = [BitConverter]::ToString($contentHash.ComputeHash([System.IO.File]::ReadAllBytes($detectionPath))).Replace('-', '') }
            finally { $contentHash.Dispose() }
        }
        $null = $builder.Append('DetectionScriptContent=').Append($content).Append("`n")
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($builder.ToString()))
        return ([BitConverter]::ToString($hash).Replace('-', '').Substring(0, 12).ToLowerInvariant())
    }
    finally { $sha.Dispose() }
}

function Get-PackageDefinitionFingerprint {
    <# Liest den Definitions-Stempel aus einem deploy.ps1. Leer: das Paket wurde ohne ihn gebaut (aelter als der Stempel). #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$DeployScriptPath)

    if ([string]::IsNullOrWhiteSpace($DeployScriptPath)) { return '' }
    if (-not (Test-Path -LiteralPath $DeployScriptPath)) { return '' }
    $match = [regex]::Match((Get-Content -LiteralPath $DeployScriptPath -Raw), '(?m)^#\s*ToolDefinitionFingerprint:[ \t]*(\S*)')
    if (-not $match.Success) { return '' }
    $value = $match.Groups[1].Value
    if ($value -eq '#DEFFP#') { return '' }
    return $value
}

function Get-PackageContentFingerprint {
    <#
        Kurz-Hash ueber das, was ein Mensch im Paket aendert: Invoke-AppDeployToolkit.ps1, Config\, Files\ und SupportFiles\ unter in\.
        deploy.ps1 schreibt ihn in den Vermerk der App; das Inventar vergleicht ihn mit dem Ordner von heute. So fuehrt eine
        Handkorrektur nach dem Veroeffentlichen wieder zu "publish". Grosse Dateien: Laenge, erstes und letztes MB.
    #>
    param([Parameter(Mandatory = $true)][string]$PackageFolder)
    $in = Join-Path $PackageFolder 'in'
    if (-not (Test-Path -LiteralPath $in -PathType Container)) { return '' }
    $files = @()
    $script = Join-Path $in 'Invoke-AppDeployToolkit.ps1'
    if (Test-Path -LiteralPath $script) { $files += Get-Item -LiteralPath $script }
    foreach ($name in 'Config', 'Files', 'SupportFiles') {
        $folder = Join-Path $in $name
        if (Test-Path -LiteralPath $folder) { $files += @(Get-ChildItem -LiteralPath $folder -Recurse -File -Force) }
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $builder = New-Object System.Text.StringBuilder
        $root = (Get-Item -LiteralPath $in).FullName.TrimEnd('\')
        foreach ($file in @($files | Sort-Object FullName)) {
            $part = 1MB
            $stream = New-Object System.IO.FileStream($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
            try {
                if ($stream.Length -le 4 * $part) { $hash = $sha.ComputeHash($stream) }
                else {
                    $buffer = New-Object byte[] (2 * $part)
                    $null = $stream.Read($buffer, 0, $part)
                    $null = $stream.Seek(-$part, [System.IO.SeekOrigin]::End)
                    $null = $stream.Read($buffer, $part, $part)
                    $hash = $sha.ComputeHash($buffer)
                }
            }
            finally { $stream.Dispose() }
            $null = $builder.Append($file.FullName.Substring($root.Length).ToLowerInvariant()).Append('|').Append($file.Length).Append('|').Append([BitConverter]::ToString($hash)).Append("`n")
        }
        $final = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($builder.ToString()))
        return ([BitConverter]::ToString($final).Replace('-', '').Substring(0, 12).ToLowerInvariant())
    }
    finally { $sha.Dispose() }
}

function Get-IntuneAppContentFingerprint {
    <# Liest den Inhalts-Stempel aus dem Vermerk einer Intune-App. Leer: veroeffentlicht, bevor es ihn gab - dann ist keine Aussage moeglich. #>
    param([Parameter(Mandatory = $true)]$App)
    $match = [regex]::Match([string]$App.notes, '^Created by IntuneWin32Helper[^;]*;.*;\s*content\s+([0-9a-f]{12})\s*$')
    if ($match.Success) { return $match.Groups[1].Value }
    return ''
}

function Format-IntuneAppNotes {
    <#
        Der Vermerk, den deploy.ps1 beim Anlegen UND beim Update in die App schreibt:
        "Created by IntuneWin32Helper <Version>; definition <Stempel>". Der Anfang zeigt, dass die App von diesem
        Werkzeug stammt (Test-IntuneAppCreatedByTool); der Stempel ist der Stand der Definition, aus der das Paket
        gebaut wurde (Get-DefinitionFingerprint). Ohne Stempel (Paket aus der Zeit davor) bleibt nur der Anfang.
    #>
    param(
        [AllowEmptyString()][string]$ToolVersion = '',
        [AllowEmptyString()][string]$DefinitionFingerprint = '',
        [AllowEmptyString()][string]$ContentFingerprint = ''
    )
    $text = ('Created by IntuneWin32Helper {0}' -f $ToolVersion).TrimEnd()
    if ($DefinitionFingerprint -match '^[0-9a-f]{12}$') {
        $text += ('; definition {0}' -f $DefinitionFingerprint)
        if ($ContentFingerprint -match '^[0-9a-f]{12}$') { $text += ('; content {0}' -f $ContentFingerprint) }
    }
    return $text
}

function Get-IntuneAppDefinitionFingerprint {
    <# Liest den Definitions-Stempel aus dem Vermerk einer Intune-App. Leer: die App hat keinen (angelegt vor dem Stempel, von Hand oder fremd). #>
    param([Parameter(Mandatory = $true)]$App)
    $match = [regex]::Match([string]$App.notes, '^Created by IntuneWin32Helper[^;]*;\s*definition\s+([0-9a-f]{12})\s*(?:;.*)?$')
    if ($match.Success) { return $match.Groups[1].Value }
    return ''
}

function ConvertTo-PsDqLiteral {
    <#
        Text als INHALT eines doppelt angefuehrten PowerShell-Strings ("..."). Maskiert ` (Backtick), $ (sonst wuerde $(...) im
        fertigen deploy.ps1 / detection.ps1 ausgefuehrt, als Admin bzw. SYSTEM) und alle Zeichen, die PowerShell als doppeltes
        Anfuehrungszeichen liest: " sowie die typografischen U+201C, U+201D, U+201E. Der Apostroph ist im doppelt angefuehrten
        String harmlos und bleibt.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $t = $Text.Replace('`', '``').Replace('$', '`$')
    foreach ($q in '"', [string][char]0x201C, [string][char]0x201D, [string][char]0x201E) { $t = $t.Replace($q, '`' + $q) }
    $t
}

function Expand-TemplateText {
    <#
        Setzt die #TOKEN#-Platzhalter einer Vorlage in EINEM Durchgang ein (ein Wert, der selbst wie ein Token aussieht, wird nicht
        nochmal ersetzt) und maskiert jeden Wert fuer den doppelt angefuehrten String, in dem die Vorlage ihn verwendet.
        Frueher: -replace mit dem Rohwert, dort war "$" ein Ersetzungszeichen und ein Name wie O'Brien oder $(...) zerstoerte
        bzw. veraenderte das erzeugte Skript.
    #>
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string[]]$Lines, [Parameter(Mandatory = $true)][hashtable]$Values)
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{
        param($m)
        if ($Values.ContainsKey($m.Value)) { ConvertTo-PsDqLiteral -Text ([string]$Values[$m.Value]) } else { $m.Value }
    }
    foreach ($line in $Lines) { [regex]::Replace($line, '#[A-Z]+#', $evaluator) }
}

function Get-ArpSearchName {
    <#
        Der Name, unter dem die App in der Programmliste (Uninstall-Schluessel)
        gesucht wird - fuer Erkennung UND Deinstallation. Apps.csv-Spalte
        "ArpName"; leer heisst: wie DisplayName (Standard).

        Die beiden stimmen nicht immer ueberein: VC++ heisst seit 14.50 in der
        Programmliste "... v14 Redistributable" statt "2015-2022". Ohne eigene
        Spalte muesste die Erkennung dann von Hand angepasst werden.
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$DisplayName,
        [AllowEmptyString()][AllowNull()][string]$ArpName
    )
    if (-not [string]::IsNullOrWhiteSpace($ArpName)) { return $ArpName.Trim() }
    return $DisplayName
}

function Write-DetectionScript {
    <#
        .SYNOPSIS
        Erzeugt detection.ps1 eines App-Ordners aus der aktuellen Vorlage.

        .DESCRIPTION
        Build-AppPackage ist der einzige Aufrufer - wie Write-DeployScript fuer deploy.ps1. Ein Paket aus einer
        aelteren Vorlage wird nicht an Ort und Stelle repariert, sondern mit Build package neu gebaut: der
        Vorlagen-Stempel gilt fuer ALLE Vorlagen, und eine Korrektur wie "kein HKCU" erreicht ein bestehendes Paket
        nur so.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$AppFolder,
        [Parameter(Mandatory = $true)][string]$AppName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AppVersion,
        [Parameter(Mandatory = $true)][string]$RootDir,
        [AllowEmptyString()][string]$ProgramId = '',
        [AllowEmptyString()][string]$ArpName = ''
    )

    $target = Join-Path $AppFolder 'detection.ps1'
    if ($AppVersion -eq 'LatestAvailable') {
        if ([string]::IsNullOrWhiteSpace($ProgramId)) { throw "Write-DetectionScript: WinGet app '$AppName' without ProgramID" }
        $template = Get-Content -LiteralPath (Join-Path $RootDir 'Templates\detection_template-WinGetApp.ps1')
        $template.Replace('WINGETPROGRAMID', (ConvertTo-PsDqLiteral -Text $ProgramId)) | Out-File $target -Encoding utf8 -Force
    }
    else {
        $template = Get-Content -LiteralPath (Join-Path $RootDir 'Templates\detection_template.ps1')
        Expand-TemplateText -Lines $template -Values @{
            '#DN#' = $AppName; '#VER#' = $AppVersion; '#ARPNAME#' = (Get-ArpSearchName -DisplayName $AppName -ArpName $ArpName)
        } | Out-File $target -Encoding utf8 -Force
    }
}

function Resolve-DetectionScriptPath {
    <#
        Apps.csv-Spalte "DetectionScript": der Pfad eines fertigen Erkennungsskripts, absolut oder relativ zum
        Tool-Ordner. Leer heisst: kein eigenes Skript, detection.ps1 entsteht aus der Vorlage (ArpName / WinGet).
        Gibt den aufgeloesten Pfad zurueck, bei leerem Wert ''.
    #>
    param(
        [AllowEmptyString()][AllowNull()][string]$Path,
        [Parameter(Mandatory = $true)][string]$RootDir
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $clean = $Path.Trim().Trim('"')
    if ([System.IO.Path]::IsPathRooted($clean)) { return $clean }
    return (Join-Path $RootDir $clean)
}

function Get-DetectionConflict {
    <#
        Eine App hat EINE Erkennungsregel: ein eigenes Skript (DetectionScript) oder der MSI-ProductCode (nativ).
        Beides gesetzt ist ein Widerspruch - deploy.ps1 liesse still den ProductCode gewinnen. Liefert den Grund
        oder $null. Gemeinsam benutzt von Test-AppRecord (Editor) und Build-AppPackage (von Hand editierte CSV).
    #>
    param([Parameter(Mandatory = $true)]$Record)
    if (-not [string]::IsNullOrWhiteSpace([string]$Record.DetectionScript) -and -not [string]::IsNullOrWhiteSpace([string]$Record.MsiProductCode)) {
        return 'DetectionScript and MsiProductCode are both set - an app has one detection rule. Empty one of them.'
    }
    return $null
}

function Copy-DetectionScript {
    <#
        Legt ein fertiges Erkennungsskript als detection.ps1 in den Paketordner - der Gegenpart zu
        Write-DetectionScript (Vorlage). Build-AppPackage ist der einzige Aufrufer. Das Skript wird unveraendert
        kopiert (Bytes, Kodierung). Es muss existieren und sich parsen lassen: ein Skript mit Syntaxfehler
        meldet in Intune immer "nicht installiert" und die App wuerde endlos neu installiert.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$AppFolder,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$ScriptPath,
        [Parameter(Mandatory = $true)][string]$RootDir
    )

    $source = Resolve-DetectionScriptPath -Path $ScriptPath -RootDir $RootDir
    if (-not $source) { throw 'Copy-DetectionScript: DetectionScript is empty.' }
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw ("DetectionScript '{0}' does not exist (Apps.csv column DetectionScript; a relative path starts at the tool folder)." -f $source) }
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count -gt 0) {
        throw ("DetectionScript '{0}' has a syntax error (line {1}): {2}" -f $source, $parseErrors[0].Extent.StartLineNumber, $parseErrors[0].Message)
    }
    Copy-Item -LiteralPath $source -Destination (Join-Path $AppFolder 'detection.ps1') -Force
}

function ConvertTo-InteractiveFlag {
    <#
        Normalisiert die Apps.csv-Spalte "Interactive" auf 'true' oder ''.
        Leer (und alles andere) heisst: Standard, ohne Dialog und ohne ServiceUI.
    #>
    param([AllowEmptyString()][AllowNull()][string]$Value)
    if ($Value -match '^\s*(?i)(true|1|yes|ja|x)\s*$') { return 'true' }
    return ''
}

function Get-DeployCommandLine {
    <#
        .SYNOPSIS
        Install- und Uninstall-Befehl fuer Intune - die EINZIGE Stelle, die
        ueber ServiceUI entscheidet.

        .DESCRIPTION
        Standard (Apps.csv-Spalte "Interactive" leer): PSADT still in Session 0,
        OHNE ServiceUI. ServiceUI holt den Prozess als SYSTEM in die Sitzung des
        Benutzers; mit -DeployMode Silent zeigt PSADT dort aber ohnehin keinen
        Dialog. Uebrig bliebe nur das Risiko: startet ein Setup die App nach der
        Installation selbst (z. B. Greenshot), laeuft sie danach als SYSTEM auf
        dem Desktop des Benutzers. Ein SYSTEM-Prozess mit Dateidialogen ist ein
        Weg zur Rechteausweitung.

        Interactive = true: ServiceUI plus PSADT ohne "Silent" (DeployMode Auto),
        damit Dialoge wie "App bitte schliessen" wirklich erscheinen. Das
        Restrisiko bleibt fuer genau diese Pakete: startet ihr Setup die App
        selbst, laeuft sie als SYSTEM beim Benutzer.

        .OUTPUTS
        Objekt mit Install, Uninstall und NeedsServiceUI.
    #>
    param([AllowEmptyString()][AllowNull()][string]$Interactive)

    if ((ConvertTo-InteractiveFlag -Value $Interactive) -eq 'true') {
        return [pscustomobject]@{
            Install        = 'ServiceUi.exe -Process:Explorer.exe Invoke-AppDeployToolkit.exe -DeploymentType Install'
            Uninstall      = 'ServiceUi.exe -Process:Explorer.exe Invoke-AppDeployToolkit.exe -DeploymentType Uninstall'
            NeedsServiceUI = $true
        }
    }
    return [pscustomobject]@{
        Install        = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        Uninstall      = 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'
        NeedsServiceUI = $false
    }
}

function Write-DeployScript {
    <#
        .SYNOPSIS
        Erzeugt das deploy.ps1 eines App-Ordners aus der aktuellen Vorlage.

        .DESCRIPTION
        Build-AppPackage ist der einzige Aufrufer: ein Paket entsteht nur beim Bauen (Build package), auch wenn die
        Vorlage sich geaendert hat. Das Inventar zeigt ein Paket aus einer aelteren Vorlage ("template outdated") und
        verlangt dann den Bau; Publish erneuert nichts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$AppFolder,
        [Parameter(Mandatory = $true)][string]$AppName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AppVersion,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Publisher,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Description,
        [Parameter(Mandatory = $true)][string]$RootDir,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$ToolVersion,

        # Requirement Rule je App. Leer bedeutet die Vorgaben x64 / W10_20H2 -
        # Apps.csv-Zeilen ohne diese Spalten bekommen also diese Standardwerte.
        [AllowEmptyString()][string]$Architecture = '',
        [AllowEmptyString()][string]$MinimumOS = '',

        # MSI-ProductCode aus Apps.csv. Ist er gesetzt, erkennt Intune die App
        # nativ ueber den ProductCode statt ueber ein Skript.
        [AllowEmptyString()][string]$MsiProductCode = '',

        # Apps.csv-Spalte "Interactive": 'true' = PSADT-Dialoge ueber ServiceUI,
        # leer = still und ohne ServiceUI (siehe Get-DeployCommandLine).
        [AllowEmptyString()][string]$Interactive = '',

        # Stand der Definition, aus der gebaut wird (Get-DefinitionFingerprint). Leer = unbekannt (das Inventar
        # zeigt das Paket dann als "built before the definition stamp").
        [AllowEmptyString()][string]$DefinitionFingerprint = ''
    )

    $templatePath = Join-Path (Join-Path $RootDir "Templates") "deploy_template.ps1"
    if (-not (Test-Path -LiteralPath $templatePath)) {
        throw "Deploy template not found: $templatePath"
    }

    $template = Get-Content -LiteralPath $templatePath
    Expand-TemplateText -Lines $template -Values @{
        '#ROOT#' = $RootDir; '#DN#' = $AppName; '#PN#' = $AppName; '#PUB#' = $Publisher; '#DM#' = 'DetectionScript'
        '#VER#' = $AppVersion; '#DESC#' = $Description; '#TOOLVER#' = $ToolVersion; '#ARCH#' = $Architecture; '#MINOS#' = $MinimumOS
        '#MSIPRODUCTCODE#' = $MsiProductCode; '#INTERACTIVE#' = (ConvertTo-InteractiveFlag -Value $Interactive)
        '#TPLFP#' = (Get-TemplateFingerprint -RootDir $RootDir); '#DEFFP#' = $DefinitionFingerprint
    } | Out-File (Join-Path $AppFolder "deploy.ps1") -Encoding utf8 -Force
}

# ============================================================================
#  Paketordner lesen
#  Auf oberster Ebene, damit jeder Aufrufer dieselbe Quelle benutzt.
# ============================================================================
function Parse-AppFolderName {
    param(
        [Parameter(Mandatory=$true)]
        [string]$FolderName,
        [Parameter(Mandatory=$false)]
        [string]$Delimiter = ' - '
    )

    # Standardwerte
    $appName = $FolderName
    $appVersion = ''

    if ($FolderName -and $Delimiter -and $FolderName.Contains($Delimiter)) {
        $lastIndex = $FolderName.LastIndexOf($Delimiter)
        if ($lastIndex -ge 0) {
            $left  = $FolderName.Substring(0, $lastIndex)
            $right = $FolderName.Substring($lastIndex + $Delimiter.Length)
            if ($left)  { $appName    = $left.Trim() }
            if ($right) { $appVersion = $right.Trim() }
        }
    }

    # Rückgabe als Objekt
    return [pscustomobject]@{
        AppName    = $appName
        AppVersion = $appVersion
    }
}

function Get-DeployScripts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PacketRoot,

        [Parameter(Mandatory = $false)]
        [string]$Delimiter = ' - ',

        [Parameter(Mandatory = $false)]
        [switch]$Recurse,

        [Parameter(Mandatory = $false)]
        [string]$ExportCsvPath
    )

    if (-not (Test-Path -LiteralPath $PacketRoot)) {
        throw "PacketRoot does not exist: $PacketRoot"
    }

    # Unterverzeichnisse holen (optional rekursiv)
    if ($Recurse) {
        $dirs = Get-ChildItem -LiteralPath $PacketRoot -Directory -Recurse
    } else {
        $dirs = Get-ChildItem -LiteralPath $PacketRoot -Directory
    }

    $results = @()

    foreach ($dir in $dirs) {
        $deployPath = Join-Path -Path $dir.FullName -ChildPath 'deploy.ps1'

        if (Test-Path -LiteralPath $deployPath) {
            $parsed = Parse-AppFolderName -FolderName $dir.Name -Delimiter $Delimiter

            $fi = Get-Item -LiteralPath $deployPath
            $obj = [pscustomobject]@{
                AppName      = $parsed.AppName
                AppVersion   = $parsed.AppVersion
                LastModified = $fi.LastWriteTime
                FullPath     = $fi.FullName
            }

            $results += $obj
        }
    }

    # Optional: CSV exportieren
    if ($ExportCsvPath -and $ExportCsvPath.Trim().Length -gt 0) {
        try {
            $results | Export-Csv -Path $ExportCsvPath -NoTypeInformation -Encoding UTF8 -Delimiter ';'
        } catch {
            Write-Warning ("Konnte CSV nicht schreiben: {0}" -f (Format-ErrorDetail $_))
        }
    }

    return $results
}
