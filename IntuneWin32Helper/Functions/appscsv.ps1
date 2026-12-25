# ============================================================================
#  Apps.csv: die Definitionen lesen, pruefen, schreiben (Save-AppsCsv ist der einzige Schreiber).
# ============================================================================

function Get-AppsCsvColumns {
    <#
        Die Spalten von Apps.csv: die bekannten in fester Reihenfolge, danach
        alles, was Zeilen sonst noch mitbringen (eine eigene Spalte darf beim
        Speichern nicht verschwinden). EINE Quelle fuer Lesen, Bearbeiten und
        Speichern - der Bearbeitungsdialog zeigt genau diese Spalten.
    #>
    [CmdletBinding()]
    param($Definitions = @())

    # Aufgegebene Spalten: aeltere Apps.csv tragen sie noch. Sie werden nicht mehr als eigene Spalte
    # behandelt, sondern fallen beim naechsten Speichern weg (PackageName las kein Code - der Paketname
    # kommt aus DisplayName).
    $retired = @('PackageName')
    $columns = New-Object System.Collections.ArrayList
    foreach ($name in @('ProgramID', 'Publisher', 'DisplayName', 'Version', 'WinGetParams', 'SingleMSI',
                        'InstallCmd', 'UninstallCmd', 'logoURL', 'Architecture', 'MinimumOS', 'MsiProductCode', 'Interactive', 'ArpName', 'DetectionScript')) {
        $null = $columns.Add($name)
    }
    foreach ($definition in @($Definitions)) {
        if ($null -eq $definition) { continue }
        foreach ($name in $definition.PSObject.Properties.Name) {
            if ($name -ne '__InternalId' -and $retired -notcontains $name -and ($columns -notcontains $name)) { $null = $columns.Add($name) }
        }
    }
    return @($columns)
}

function Get-AppsCsvPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootDir)
    return (Join-Path $RootDir 'Apps.csv')
}

function Read-AppsCsv {
    <# Einziger Lesepfad fuer Apps.csv. Fehlt die Datei, gibt es keine Definitionen. #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootDir)

    $path = Get-AppsCsvPath -RootDir $RootDir
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $script:AppsCsvSeen = @{ Path = $path; Hash = (Get-BytesHash -Bytes $bytes) }

    # Excel speichert je nach Auswahl UTF-8, ANSI oder UTF-16, mit Semikolon, Komma oder Tabulator. Falsch gelesen gingen Umlaute
    # beim naechsten Speichern verloren, oder die Liste waere ohne Meldung leer.
    $encoding = 'UTF-8'
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $text = [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2); $encoding = 'UTF-16' }
    else {
        try { $text = (New-Object System.Text.UTF8Encoding $false, $true).GetString($bytes) }
        catch { $text = [System.Text.Encoding]::Default.GetString($bytes); $encoding = 'ANSI' }
    }
    $text = $text.TrimStart([char]0xFEFF)
    if (-not $text.Trim()) { return @() }
    $header = ($text -split "\r?\n", 2)[0]
    $delimiter = @(';', ',', "`t") | Where-Object { $names = @($header.Split($_) | ForEach-Object { $_.Trim().Trim('"') }); $names -contains 'DisplayName' -and $names -contains 'Version' } | Select-Object -First 1
    if (-not $delimiter) { throw ("{0}: the first line has no columns DisplayName and Version (separated by semicolon, comma or tab)." -f $path) }
    if ($encoding -ne 'UTF-8' -or $delimiter -ne ';') {
        Write-Host ("Apps.csv is {0} with '{1}' as separator (saved by Excel?) - read as such; the next change saves it as UTF-8 with semicolons." -f $encoding, $(if ($delimiter -eq "`t") { 'tab' } else { $delimiter })) -ForegroundColor Yellow
    }

    if ($encoding -eq 'UTF-8') { $rows = @(Import-Csv -LiteralPath $path -Delimiter $delimiter -Encoding UTF8) }
    else {
        $copy = [System.IO.Path]::GetTempFileName()
        try {
            [System.IO.File]::WriteAllText($copy, $text, (New-Object System.Text.UTF8Encoding $true))
            $rows = @(Import-Csv -LiteralPath $copy -Delimiter $delimiter -Encoding UTF8)
        }
        finally { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue }
    }
    # Leerzeilen (Excel schreibt sie als ;;;;) sind keine Definitionen
    return @($rows | Where-Object { @($_.PSObject.Properties.Value | Where-Object { ([string]$_).Trim() }).Count -gt 0 })
}

function Get-BytesHash {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)) } finally { $sha.Dispose() }
}

function Save-AppsCsv {
    <#
        Einziger Schreibpfad fuer Apps.csv. Sortiert nach Name und Version,
        schreibt alle Spalten (auch eigene) und behaelt das Format bei:
        Semikolon, alles in Anfuehrungszeichen, UTF-8 mit BOM.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RootDir,
        [AllowEmptyCollection()]$Rows = @()
    )

    $path    = Get-AppsCsvPath -RootDir $RootDir
    $columns = @(Get-AppsCsvColumns -Definitions $Rows)

    # Hat jemand die Datei geaendert, seit sie gelesen wurde (Kollege, Excel)? Dann nicht ueberschreiben.
    if (Test-Path -LiteralPath $path) {
        $now = Get-BytesHash -Bytes ([System.IO.File]::ReadAllBytes($path))
        if ($script:AppsCsvSeen -and $script:AppsCsvSeen.Path -eq $path -and $script:AppsCsvSeen.Hash -ne $now) {
            throw 'Apps.csv was changed by someone else since it was read. Nothing was saved, the list is read again now - please repeat the change.'
        }
        Copy-Item -LiteralPath $path -Destination "$path.bak" -Force   # der Stand vor dieser Aenderung
    }

    # Stabil sortieren: Sort-Object ist unter 5.1 nicht stabil, und ein zweiter Sortierschluessel
    # (Version) vertauscht sonst Zeilen gleichen Namens bei jedem Speichern - die Datei zeigt
    # dann Aenderungen, die keine sind. Gleiche Namen behalten ihre Reihenfolge.
    $position = 0
    $ordered = @(@($Rows) | ForEach-Object { [pscustomobject]@{ Row = $_; Position = $position++ } } | Sort-Object { [string]$_.Row.DisplayName }, Position | ForEach-Object {
        $row = $_.Row
        $copy = [ordered]@{}
        foreach ($column in $columns) { $copy[$column] = [string]$row.$column }
        [pscustomobject]$copy
    })

    if ($ordered.Count -gt 0) {
        $ordered | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8 -Delimiter ';'
    }
    else {
        # Export-Csv schreibt ohne Zeilen auch keine Kopfzeile - dann waere die Datei leer.
        ('"' + ($columns -join '";"') + '"') | Set-Content -LiteralPath $path -Encoding UTF8
    }
    $script:AppsCsvSeen = @{ Path = $path; Hash = (Get-BytesHash -Bytes ([System.IO.File]::ReadAllBytes($path))) }
}

function Get-AppRecordProblem {
    <#
        Der Grund, warum aus diesem Datensatz kein brauchbares Paket wird, sonst $null. Gemeinsam benutzt vom Editor
        (Test-AppRecord) und von Build-AppPackage - Apps.csv wird auch von Hand bearbeitet, und ohne diese Pruefung fiel
        ein falscher Wert erst beim Packen, beim Upload oder auf dem Client auf.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Record)

    $name    = [string]$Record.DisplayName
    $version = [string]$Record.Version
    if (-not $name.Trim())    { return 'DisplayName is empty - the application name and the package folder come from it.' }
    if (-not $version.Trim()) { return 'Version is empty - use LatestAvailable for a WinGet app.' }

    # Name und Version bilden den Ordnernamen
    foreach ($field in 'DisplayName', 'Version') {
        $value = [string]$Record.$field
        # [ ] und ` sind im Ordnernamen erlaubt, aber Platzhalterzeichen der PowerShell-Pfade: PSADT und IntuneWin32App faenden den Ordner nicht
        $notAllowed = [System.IO.Path]::GetInvalidFileNameChars() + [char[]]'[]`'
        $bad = @($value.ToCharArray() | Where-Object { $notAllowed -contains $_ } | Select-Object -Unique)
        if ($bad.Count -gt 0) {
            $shown = ($bad | ForEach-Object { if ([int]$_ -lt 32) { 'control character {0}' -f [int]$_ } else { [string]$_ } }) -join ' '
            return ("{0} '{1}' contains characters that cannot be used for the package folder: {2}" -f $field, $value, $shown)
        }
    }
    foreach ($field in 'DisplayName', 'Version') {
        if ([string]$Record.$field -ne ([string]$Record.$field).Trim()) { return "$field '$([string]$Record.$field)' starts or ends with a space - the package would never be matched to this row." }
    }
    if (-not ([string]$Record.Publisher).Trim()) { return 'Publisher is empty - Intune requires one.' }
    $arp = [string]$Record.ArpName
    if ($arp -match '[\*\?\[\]`]') { return "ArpName '$arp' contains a wildcard character (* ? [ ] or the backtick) - it is compared as the beginning of the name, and the uninstall removes every match." }
    $code = ([string]$Record.MsiProductCode).Trim()
    if ($code -and $code -notmatch '^\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}$') { return "MsiProductCode '$code' is not a product code like {23170F69-40C1-2702-2409-000001000000}." }
    if ($code -and $version.Trim() -ne 'LatestAvailable' -and $version.Trim() -notmatch '^\d+(\.\d+){1,3}$') { return "Version '$version' cannot be compared by the native MSI detection - use 2 to 4 numbers, or leave MsiProductCode empty." }
    if ($version -match '[. ]$') { return "Version '$version' ends with a dot or a space - Windows drops it from the folder name." }

    $id = ([string]$Record.ProgramID).Trim()
    if ($version.Trim() -eq 'LatestAvailable' -and -not $id) { return 'ProgramID is empty - LatestAvailable needs the WinGet id of the app.' }
    if ($id -match '["''`$;|&<>\s\u201C-\u201E\u2018-\u201B]') { return "ProgramID '$id' is not a WinGet id - quotes, spaces and shell characters are not allowed." }

    $choices = Get-RequirementRuleChoices
    foreach ($rule in @{ Field = 'Architecture'; Valid = $choices.Architecture }, @{ Field = 'MinimumOS'; Valid = $choices.MinimumOS }) {
        $value = ([string]$Record.($rule.Field)).Trim()
        if ($value -and $rule.Valid -notcontains $value) {
            return ("{0} '{1}' is not a valid value. Allowed: {2} (or empty for the default)." -f $rule.Field, $value, ($rule.Valid -join ', '))
        }
    }

    # Die Befehle landen woertlich in Invoke-AppDeployToolkit.ps1
    foreach ($field in 'InstallCmd', 'UninstallCmd') {
        $code = [string]$Record.$field
        if (-not $code.Trim()) { continue }
        $tokens = $null; $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) {
            return ("{0} is not valid PowerShell, line {1}: {2}" -f $field, $errors[0].Extent.StartLineNumber, $errors[0].Message)
        }
    }

    return (Get-DetectionConflict -Record $Record)
}

function Test-AppRecord {
    <# Liefert den Grund, warum ein Datensatz so nicht gespeichert werden soll, sonst $null. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Record,
        $Others = @()
    )

    $name    = ([string]$Record.DisplayName).Trim()
    $version = ([string]$Record.Version).Trim()
    $problem = Get-AppRecordProblem -Record $Record
    if ($problem) { return $problem }

    $clash = @(@($Others) | Where-Object { ([string]$_.DisplayName).Trim() -eq $name -and ([string]$_.Version).Trim() -eq $version })
    if ($clash.Count -gt 0) {
        return ("'{0} - {1}' already exists. Name and version make the package folder name and must be unique." -f $name, $version)
    }
    return $null
}

function Edit-AppRecord {
    <#
        Oeffnet den Bearbeitungsdialog fuer einen Datensatz (oder einen leeren) und
        gibt das Ergebnis als Objekt zurueck - $null bei Abbruch.
    #>
    [CmdletBinding()]
    param(
        $Record,
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string[]]$ColumnOrder,
        [System.Collections.IDictionary]$Info,
        $Others = @()
    )

    $hash = @{}
    foreach ($column in $ColumnOrder) {
        if ($Record) { $hash[$column] = [string]$Record.$column } else { $hash[$column] = '' }
    }

    $edited = Open-EditDialog -item $hash -title $Title -PropertyOrder $ColumnOrder -Info $Info -Others $Others
    $edited = @($edited | Where-Object { $_ -is [System.Collections.IDictionary] }) | Select-Object -First 1
    if (-not $edited) { return $null }

    $result = [ordered]@{}
    foreach ($column in $ColumnOrder) { $result[$column] = [string]$edited[$column] }
    return [pscustomobject]$result
}
